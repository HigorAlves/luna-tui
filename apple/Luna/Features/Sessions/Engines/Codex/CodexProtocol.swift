import Foundation
import LunaCore

/// Codex's app-server protocol (v2), the parts a session needs. Shapes from
/// `codex app-server generate-json-schema`, Codex CLI 0.162.1 (docs/notch/AGENTS.md).
enum CodexProtocol {
    static var initializeParams: [String: Any] {
        ["clientInfo": ["name": "luna", "title": "Luna",
                        "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"]]
    }
    static var modelListParams: [String: Any] { [:] }
    static var skillsListParams: [String: Any] { [:] }

    /// Edits inside the folder are allowed; commands beyond it ask first.
    static func threadStartParams(cwd: URL, model: String?) -> [String: Any] {
        var p: [String: Any] = ["cwd": cwd.path, "approvalPolicy": "on-request", "sandbox": "workspace-write"]
        if let model { p["model"] = model }
        return p
    }

    static func threadResumeParams(threadId: String) -> [String: Any] { ["threadId": threadId] }

    /// The mode chip's sandbox, as the protocol spells it.
    static func sandboxPolicy(_ mode: String) -> [String: Any] {
        switch mode {
        case "read-only": ["type": "readOnly"]
        default:          ["type": "workspaceWrite"]
        }
    }

    /// A turn: the text, with a skill ahead of it when one was picked.
    static func turnStartParams(threadId: String, text: String, model: String?, sandbox: String, skill: AgentCommand?, effort: String? = nil) -> [String: Any] {
        var input: [[String: Any]] = []
        if let skill { input.append(["type": "skill", "name": skill.name, "path": skill.path ?? ""]) }
        input.append(["type": "text", "text": text])
        var p: [String: Any] = ["threadId": threadId, "input": input, "sandboxPolicy": sandboxPolicy(sandbox)]
        if let model { p["model"] = model }
        if let effort, effort != "default" { p["effort"] = effort }
        return p
    }

    static func turnInterruptParams(threadId: String, turnId: String) -> [String: String] {
        ["threadId": threadId, "turnId": turnId]
    }

    /// `model/list`'s rows the picker shows: the visible ones, as the server names them.
    static func models(fromListResult result: [String: JSONValue]) -> [AgentModel] {
        (result["data"]?.array ?? []).compactMap { row in
            guard row["hidden"]?.bool != true, let id = row["id"]?.string else { return nil }
            return AgentModel(id: id, label: row["displayName"]?.string ?? id)
        }
    }

    /// `skills/list`'s enabled rows, sorted by name, for the slash palette.
    static func commands(fromSkillsResult result: [String: JSONValue]) -> [AgentCommand] {
        (result["data"]?.array ?? []).compactMap { row -> AgentCommand? in
            guard row["enabled"]?.bool != false, let name = row["name"]?.string else { return nil }
            return AgentCommand(name: name, description: row["shortDescription"]?.string ?? row["description"]?.string ?? "",
                                isSkill: true, path: row["path"]?.string)
        }.sorted { $0.name < $1.name }
    }

    /// What an incoming message means to the session; empty for what it does not show.
    static func events(_ incoming: JSONRPC.Incoming) -> [AgentEvent] {
        switch incoming {
        case .notification(let method, let p):
            switch method {
            case "thread/started":
                return p["thread"]?["id"]?.string.map { [.started(sessionId: $0)] } ?? []
            case "thread/name/updated":
                // A name set in Codex (or by Luna): the session's name follows it.
                return p["threadName"]?.string.map { [.named($0)] } ?? []
            case "item/agentMessage/delta":
                return p["delta"]?.string.map { [.textDelta($0)] } ?? []
            case "item/started":
                guard let item = p["item"], item["type"]?.string == "commandExecution" else { return [] }
                return [.toolStarted(commandRecord(item))]
            case "item/completed":
                guard let item = p["item"] else { return [] }
                switch item["type"]?.string {
                case "agentMessage":
                    return item["text"]?.string.map { [.message($0)] } ?? []
                case "commandExecution":
                    let exit = item["exitCode"]?.int ?? 0
                    return [.toolFinished(id: item["id"]?.string ?? "", output: item["aggregatedOutput"]?.string ?? "", isError: exit != 0)]
                case "fileChange":
                    let id = item["id"]?.string ?? ""
                    let changes = item["changes"]?.array ?? []
                    let first = changes.first?["path"]?.string ?? ""
                    let lines = changes.flatMap { Diff.lines(unified: $0["diff"]?.string ?? "") }
                    let name = URL(fileURLWithPath: first).lastPathComponent
                    let label = changes.count > 1 ? "Edit · \(name) +\(changes.count - 1)" : "Edit · \(name)"
                    return [.toolStarted(ToolRecord(id: id, kind: .edit, label: label, detail: first, diff: lines)),
                            .toolFinished(id: id, output: "", isError: false)]
                default:
                    return []
                }
            case "turn/completed":
                let turn = p["turn"]
                if turn?["status"]?.string == "failed" { return [.failed(turn?["error"]?["message"]?.string ?? "The turn failed.")] }
                return [.turnEnded(TurnSummary(durationMs: turn?["durationMs"]?.int))]
            default:
                return []
            }
        // Codex's requests (approvals, permissions, questions) are `CodexStream`'s:
        // they join `HookServer`'s queue as `CodexAsk`s, answered there.
        case .request:
            return []
        case .response:
            return []
        }
    }

    private static func commandRecord(_ item: JSONValue) -> ToolRecord {
        let command = item["command"]?.string ?? ""
        return ToolRecord(id: item["id"]?.string ?? "", kind: .command, label: "Run · \(command.prefix(60))", detail: command)
    }
}
