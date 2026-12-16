import Foundation
import LunaCore

/// What Luna asks of `codex app-server`, PandaCode's way
/// (`providers.rs` 1289-1312, 1642-1977): the mode's whole policy is sent
/// on every start, resume and turn, so a resumed thread never keeps an
/// older, wider one. Shapes from the 0.164.0 schema (docs/notch/AGENTS.md).
enum CodexFrames {
    static var initializeParams: [String: Any] {
        ["clientInfo": ["name": "luna", "title": "Luna",
                        "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"],
         "capabilities": ["experimentalApi": true]]
    }

    /// A mode as Codex's approval policy, reviewer and sandbox.
    struct Policy {
        let approvalPolicy: String
        let reviewer: String
        let sandbox: String
        let sandboxPolicy: [String: Any]
    }

    /// Luna's Codex modes: Standard (`workspace-write`), Approve for me
    /// (`auto-review`: Codex reviews its own requests in the sandbox),
    /// Read only (`read-only`).
    static func policy(_ mode: String, cwd: URL) -> Policy {
        let workspace: [String: Any] = ["type": "workspaceWrite", "writableRoots": [cwd.path], "networkAccess": false,
                                        "excludeTmpdirEnvVar": false, "excludeSlashTmp": false]
        switch mode {
        case "read-only":
            return Policy(approvalPolicy: "never", reviewer: "user", sandbox: "read-only",
                          sandboxPolicy: ["type": "readOnly", "networkAccess": false])
        case "full-access":
            return Policy(approvalPolicy: "never", reviewer: "user", sandbox: "danger-full-access", sandboxPolicy: ["type": "dangerFullAccess"])
        case "auto-review":
            return Policy(approvalPolicy: "on-request", reviewer: "auto_review", sandbox: "workspace-write", sandboxPolicy: workspace)
        default:
            return Policy(approvalPolicy: "on-request", reviewer: "user", sandbox: "workspace-write", sandboxPolicy: workspace)
        }
    }

    /// Luna's MCP server for the run (`LunaMCPHost`), under a dotted key so
    /// the user's own servers stay.
    typealias Tools = (url: String, token: String)

    /// `provider` names Codex · API's model provider (`HarnessCredentials`);
    /// nil leaves the user's own.
    /// `mcpOff`: your MCP servers switched off for Luna's sessions (`MCPServers.codexOff`), `enabled = false` for this thread.
    static func threadStart(cwd: URL, model: String?, mode: String, effort: String?, mcpConfig: Tools?, provider: String? = nil,
                            mcpOff: [String: Bool] = [:]) -> [String: Any] {
        let policy = policy(mode, cwd: cwd)
        var p: [String: Any] = ["cwd": cwd.path, "approvalPolicy": policy.approvalPolicy,
                                "approvalsReviewer": policy.reviewer, "sandbox": policy.sandbox]
        if let model, model != "default" { p["model"] = model }
        if let provider { p["modelProvider"] = provider }
        var config: [String: Any] = [:]
        if let effort, effort != "default" { config["model_reasoning_effort"] = effort }
        if let mcpConfig {
            config["mcp_servers.luna"] = ["url": mcpConfig.url, "http_headers": ["Authorization": "Bearer \(mcpConfig.token)"],
                                          "enabled": true, "required": false, "startup_timeout_sec": 15, "tool_timeout_sec": 360]
        }
        for (key, value) in mcpOff { config[key] = value }
        if !config.isEmpty { p["config"] = config }
        return p
    }

    /// The same as a start, on the saved thread; its past turns are not sent back.
    static func threadResume(threadId: String, cwd: URL, model: String?, mode: String, effort: String?, mcpConfig: Tools?,
                             provider: String? = nil, mcpOff: [String: Bool] = [:]) -> [String: Any] {
        var p = threadStart(cwd: cwd, model: model, mode: mode, effort: effort, mcpConfig: mcpConfig, provider: provider, mcpOff: mcpOff)
        p["threadId"] = threadId
        p["excludeTurns"] = true
        return p
    }

    static func turnStart(threadId: String, text: String, skill: AgentCommand?, model: String?, effort: String?,
                          mode: String, cwd: URL, images: [URL] = []) -> [String: Any] {
        let policy = policy(mode, cwd: cwd)
        var input: [[String: Any]] = [["type": "text", "text": text, "text_elements": []]]
        // Images by their path on this Mac (v2 `localImage`, verified 0.171.0, 2026-11-24).
        input += images.map { ["type": "localImage", "path": $0.path] }
        if let skill { input.append(["type": "skill", "name": skill.name, "path": skill.path ?? ""]) }
        var p: [String: Any] = ["threadId": threadId, "input": input, "approvalPolicy": policy.approvalPolicy,
                                "approvalsReviewer": policy.reviewer, "sandboxPolicy": policy.sandboxPolicy]
        if let model, model != "default" { p["model"] = model }
        if let effort, effort != "default" { p["effort"] = effort }
        return p
    }

    /// `/compact` and `/review [what]` run Codex's own requests in place of
    /// a turn (PandaCode's); anything else is nil, an ordinary turn.
    static func command(_ text: String, threadId: String) -> (method: String, params: [String: Any])? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t == "/compact" { return ("thread/compact/start", ["threadId": threadId]) }
        guard t == "/review" || t.hasPrefix("/review ") else { return nil }
        let what = t.dropFirst("/review".count).trimmingCharacters(in: .whitespaces)
        let target: [String: Any] = what.isEmpty ? ["type": "uncommittedChanges"] : ["type": "custom", "instructions": what]
        return ("review/start", ["threadId": threadId, "target": target, "delivery": "inline"])
    }

    /// A message for the turn under way; refused when it is not that turn.
    static func turnSteer(threadId: String, turnId: String, text: String) -> [String: Any] {
        ["threadId": threadId, "expectedTurnId": turnId, "input": [["type": "text", "text": text, "text_elements": []]]]
    }

    static func turnInterrupt(threadId: String, turnId: String) -> [String: Any] {
        ["threadId": threadId, "turnId": turnId]
    }

    static func modelListParams(cursor: String?) -> [String: Any] {
        var p: [String: Any] = ["limit": 100, "includeHidden": false]
        if let cursor { p["cursor"] = cursor }
        return p
    }

    /// One page of `model/list`: the visible models with their efforts, and the next page's cursor.
    static func models(fromListResult result: [String: JSONValue]) -> (models: [AgentModel], next: String?) {
        let models = (result["data"]?.array ?? []).compactMap { row -> AgentModel? in
            guard row["hidden"]?.bool != true, let id = row["id"]?.string ?? row["model"]?.string else { return nil }
            return AgentModel(id: id, label: row["displayName"]?.string ?? id,
                              efforts: (row["supportedReasoningEfforts"]?.array ?? []).compactMap { $0["reasoningEffort"]?.string },
                              description: row["description"]?.string.flatMap { $0.isEmpty ? nil : $0 })
        }
        return (models, result["nextCursor"]?.string)
    }

    /// Why `effort` cannot go with `model`, if it cannot.
    static func effortProblem(_ effort: String?, model: AgentModel?) -> String? {
        guard let effort, effort != "default", let model, !model.efforts.isEmpty, !model.efforts.contains(effort) else { return nil }
        return "\(model.label) does not take \(effort) effort. Choose another level."
    }
}
