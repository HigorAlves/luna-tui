import Foundation

/// A Claude session Luna runs, told to the notch. Its process runs without
/// the `luna` mod, so no hook speaks for it: its stream does, in the hooks'
/// own words, and `HookServer.processEvent` hears it like any session. Pure.
struct RunNotch {
    struct Note: @unchecked Sendable {
        let name: String
        let fields: [String: Any]
    }

    private var announced = false
    /// Tool calls already a step in the notch.
    private var stepped: Set<String> = []

    mutating func notes(for event: AgentEvent, in session: AgentSession) -> [Note] {
        guard let id = session.agentSessionId else { return [] }
        let base = Self.fields(session, id)
        switch event {
        case .started:
            // A run is a turn: its start is the prompt's.
            var notes: [Note] = []
            if !announced { announced = true; notes.append(Note(name: "SessionStart", fields: base)) }
            let prompt = session.messages.last { $0.role == .user }?.text ?? ""
            notes.append(Note(name: "UserPromptSubmit", fields: base.merging(["prompt": prompt]) { $1 }))
            return notes
        case .toolStarted(let row), .toolUpdated(let row):
            guard !row.detail.isEmpty, stepped.insert(row.id).inserted else { return [] }
            return [Note(name: "PreToolUse", fields: base.merging(Self.tool(row)) { $1 })]
        case .turnEnded:
            let reply = session.messages.last { $0.role == .assistant }?.text ?? ""
            return [Note(name: "Stop", fields: base.merging(["last_assistant_message": reply]) { $1 })]
        case .failed(let why):
            return [Note(name: "StopFailure", fields: base.merging(["message": why]) { $1 })]
        case .compacting:
            return [Note(name: "PreCompact", fields: base)]
        default:
            return []
        }
    }

    /// The session was closed in Luna.
    mutating func closed(_ session: AgentSession) -> [Note] {
        guard let id = session.agentSessionId else { return [] }
        return [Note(name: "SessionEnd", fields: Self.fields(session, id))]
    }

    private static func fields(_ session: AgentSession, _ id: String) -> [String: Any] {
        ["session_id": id, "cwd": session.cwd.path, "transcript_path": transcript(cwd: session.cwd.path, sessionId: id)]
    }

    /// Where Claude Code keeps a session's transcript: its folder with every
    /// character but letters and digits made a dash.
    static func transcript(cwd: String, sessionId: String) -> String {
        let folder = String(cwd.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" })
        return NSHomeDirectory() + "/.claude/projects/\(folder)/\(sessionId).jsonl"
    }

    /// A row as the hook's tool name and input, so the step reads the same.
    private static func tool(_ row: ToolRecord) -> [String: Any] {
        switch row.kind {
        case .command: ["tool_name": "Bash", "tool_input": ["command": row.detail]]
        case .edit:    ["tool_name": row.label.hasPrefix("Write") ? "Write" : "Edit", "tool_input": ["file_path": row.detail]]
        case .read:    ["tool_name": "Read", "tool_input": ["file_path": row.detail]]
        case .other:
            ["tool_name": row.label.components(separatedBy: " · ").first ?? row.label, "tool_input": ["query": row.detail]]
        }
    }
}
