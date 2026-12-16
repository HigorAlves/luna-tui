import Foundation

/// One frame for Claude's stdin, already shaped.
struct ClaudeWrite: Equatable, @unchecked Sendable {
    let json: [String: Any]
    var type: String { json["type"] as? String ?? "" }
    /// A control request's subtype (`initialize`, `interrupt`, …).
    var subtype: String? { (json["request"] as? [String: Any])?["subtype"] as? String }
    /// The stdin line: JSON escapes the newlines, so a frame is one line.
    var line: String { ModBridge.json(json) }
    static func == (a: Self, b: Self) -> Bool { a.line == b.line }
}

/// The frames Luna writes to `claude -p --input-format stream-json`, as
/// verified on 2.1.308 (docs/notch/AGENTS.md).
enum ClaudeFrames {
    /// The `request_id` of a run's `initialize`.
    static let initId = "luna-init"

    /// Asks for the models, commands and agents; the prompt waits for its answer.
    static func initialize(id: String = initId) -> ClaudeWrite {
        control(id: id, ["subtype": "initialize", "hooks": NSNull()])
    }

    /// A user message. The session id once Claude has named one.
    static func prompt(_ text: String, sessionId: String?, images: [URL] = []) -> ClaudeWrite {
        // Images ride as content blocks after the words (base64, the Messages API's shape).
        let blocks = images.compactMap(SessionImages.claudeBlock)
        let content: Any = blocks.isEmpty ? text : [["type": "text", "text": text]] + blocks
        var json: [String: Any] = ["type": "user", "message": ["role": "user", "content": content],
                                   "parent_tool_use_id": NSNull()]
        if let sessionId { json["session_id"] = sessionId }
        return ClaudeWrite(json: json)
    }

    /// Stops one background task (a shell, a server) the run started (verified 2.1.330, 2026-11-24).
    static func stopTask(_ task: String, id: String) -> ClaudeWrite { control(id: id, ["subtype": "stop_task", "task_id": task]) }

    /// Ends the turn under way; the session stays and can be resumed.
    static func interrupt(id: String) -> ClaudeWrite { control(id: id, ["subtype": "interrupt"]) }
    /// What fills the context, Claude Code's own count: "summary" answers from
    /// the last response's usage, with no token-count calls.
    static func contextUsage(id: String) -> ClaudeWrite { control(id: id, ["subtype": "get_context_usage", "detail": "summary"]) }

    /// The model for what follows; "default" is the CLI's own pick.
    static func setModel(_ model: String?, id: String) -> ClaudeWrite {
        control(id: id, ["subtype": "set_model", "model": model ?? "default"])
    }

    /// `default`, `acceptEdits`, `plan` or `bypassPermissions`, from the next tool call on.
    static func setPermissionMode(_ mode: String, id: String) -> ClaudeWrite {
        control(id: id, ["subtype": "set_permission_mode", "mode": mode])
    }

    /// The effort for what follows. Claude has no `set_effort`; the flag
    /// settings carry it (`applied.effort` changes, verified 2026-10-29).
    static func setEffort(_ effort: String?, id: String) -> ClaudeWrite {
        control(id: id, ["subtype": "apply_flag_settings", "settings": ["effortLevel": effort.map { $0 as Any } ?? NSNull()]])
    }

    /// The answer to a `can_use_tool` request: `{"behavior":"allow","updatedInput":…}`
    /// or `{"behavior":"deny","message":…}`, as `HookServer.streamDecision` makes it.
    static func permission(requestId: String, body: [String: Any]) -> ClaudeWrite {
        ClaudeWrite(json: ["type": "control_response",
                           "response": ["subtype": "success", "request_id": requestId, "response": body]])
    }

    /// A control request Claude does not get from Luna.
    static func unsupported(requestId: String) -> ClaudeWrite {
        ClaudeWrite(json: ["type": "control_response",
                           "response": ["subtype": "error", "request_id": requestId, "error": "Control request unsupported"]])
    }

    private static func control(id: String, _ request: [String: Any]) -> ClaudeWrite {
        ClaudeWrite(json: ["type": "control_request", "request_id": id, "request": request])
    }
}
