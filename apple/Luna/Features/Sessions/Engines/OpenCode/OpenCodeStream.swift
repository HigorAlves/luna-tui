import Foundation

/// OpenCode 2 as Luna reads it (Labs: Session tools), pure: its server's
/// listen line, the `/api/event` stream's events turned into `AgentEvent`s,
/// the requests a turn sends, and a permission as `HookServer`'s queue reads
/// it. Shapes from OpenCode 2.0's server as Ghostex drives it (its ACP
/// driver and session chat, 2026-10/11); not verified live here: OpenCode is
/// not installed on the Mac this was built on (docs/notch/AGENTS.md §1d).
struct OpenCodeStream: Sendable {
    /// The session this stream speaks for; events for any other are someone else's.
    var sessionId: String?
    /// Text already said, per assistant message part, so a delta is said once.
    private var opened: Set<String> = []
    private var tools: [String: String] = [:]

    init(sessionId: String? = nil) { self.sessionId = sessionId }

    /// `opencode serve` says "… listening on http://127.0.0.1:PORT" once it can be asked.
    static func listenURL(_ line: String) -> URL? {
        guard let r = line.range(of: "listening on http://") else { return nil }
        let rest = line[r.lowerBound...].dropFirst("listening on ".count)
        let url = rest.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard let u = URL(string: url), ["127.0.0.1", "localhost", "::1", "[::1]"].contains(u.host ?? "") else { return nil }
        return u
    }

    /// An SSE line's event, `data: {"type": …, "data": {…}}`.
    static func event(_ line: String) -> (kind: String, data: [String: Any])? {
        guard line.hasPrefix("data:"),
              let o = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8))) as? [String: Any],
              let kind = o["type"] as? String else { return nil }
        return (kind, o["data"] as? [String: Any] ?? [:])
    }

    /// What an event says to the session; a permission is the transport's to hold.
    mutating func receive(kind: String, data: [String: Any]) -> [AgentEvent] {
        let sid = data["sessionID"] as? String ?? (data["form"] as? [String: Any])?["sessionID"] as? String
        guard let sessionId, sid == sessionId else { return [] }
        switch kind {
        case "session.execution.started":
            return []
        case "session.text.delta":
            guard let delta = data["delta"] as? String, !delta.isEmpty else { return [] }
            let part = "\(data["assistantMessageID"] as? String ?? ""):\(data["ordinal"] as? Int ?? 0)"
            var out: [AgentEvent] = []
            if opened.insert(part).inserted { out.append(.messageStarted(id: part)) }
            out.append(.textDelta(delta))
            return out
        case "session.reasoning.delta":
            return (data["delta"] as? String).map { [.thinking($0)] } ?? []
        case "session.tool.called":
            let name = data["name"] as? String ?? data["tool"] as? String ?? "tool"
            let id = Self.toolId(data, name: name, tools: tools.count)
            let input = data["input"] as? [String: Any] ?? [:]
            let detail = ["command", "filePath", "path", "pattern", "url", "query", "description"]
                .lazy.compactMap { input[$0] as? String }.first ?? (data["title"] as? String ?? "")
            tools[id] = name
            let kind: ToolRecord.Kind = switch name.lowercased() {
            case "bash", "shell": .command
            case "edit", "write", "patch", "multiedit": .edit
            case "read", "grep", "glob", "list": .read
            default: .other
            }
            let verb = kind == .command ? "Run" : name.prefix(1).uppercased() + name.dropFirst()
            let shown = kind == .command ? detail : URL(fileURLWithPath: detail).lastPathComponent
            return [.toolStarted(ToolRecord(id: id, kind: kind, label: shown.isEmpty ? verb : "\(verb) · \(shown)", detail: detail,
                                            startedAt: Date()))]
        case "session.tool.success", "session.tool.failed":
            let name = data["name"] as? String ?? data["tool"] as? String ?? "tool"
            let id = Self.toolId(data, name: name, tools: max(0, tools.count - 1))
            let output = (data["output"] as? String) ?? ((data["error"] as? [String: Any])?["message"] as? String) ?? ""
            return [.toolFinished(id: id, output: output, isError: kind == "session.tool.failed")]
        case "session.execution.succeeded", "session.execution.interrupted":
            opened = []
            return [.turnEnded(TurnSummary())]
        case "session.execution.failed":
            opened = []
            let error = data["error"] as? [String: Any]
            return [.failed(error?["message"] as? String ?? (data["message"] as? String) ?? "OpenCode didn't finish the turn.")]
        case "session.compaction.started":
            return [.compacting]
        case "session.compaction.ended":
            return [.compacted]
        default:
            return []
        }
    }

    private static func toolId(_ data: [String: Any], name: String, tools: Int) -> String {
        data["callID"] as? String ?? data["toolCallID"] as? String ?? data["id"] as? String ?? "opencode-\(name)-\(tools)"
    }

    // MARK: - Requests

    static func createSession(directory: URL) -> [String: Any] { ["location": ["directory": directory.path]] }
    static func prompt(_ text: String) -> [String: Any] { ["text": text, "files": [] as [Any]] }

    /// The click, in OpenCode's words: once or reject, never its persistent "always".
    static func reply(_ body: String) -> [String: Any] {
        let o = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
        return ["decision": o["behavior"] as? String == "allow" ? "once" : "reject"]
    }

    /// A `permission.asked` as a hook's PermissionRequest reads, for the queue;
    /// `agent` keeps it off the notch's sessions, which are Claude Code's.
    static func permission(_ data: [String: Any], cwd: String) -> (id: String, payload: [String: Any])? {
        guard let id = data["id"] as? String, let session = data["sessionID"] as? String else { return nil }
        let action = data["action"] as? String ?? data["permission"] as? String ?? "OpenCode"
        let resources = (data["resources"] as? [String] ?? data["patterns"] as? [String] ?? []).joined(separator: "\n")
        let tool = action.lowercased() == "bash" ? "Bash" : action.lowercased() == "edit" ? "Edit" : action
        let input: [String: Any] = tool == "Edit" ? ["file_path": resources] : ["command": resources.isEmpty ? action : resources]
        return (id, ["session_id": session, "cwd": cwd, "agent": "opencode", "tool_name": tool, "tool_input": input])
    }
}
