import Foundation

/// How a turn's `claude -p` is launched, and how a tool call reads as a
/// row. The stream itself is `ClaudeProtocol`'s. Verified on 2.1.308
/// (docs/notch/AGENTS.md).
enum ClaudeStream {
    /// Tools that wait on a session that outlives the turn: a turn's process
    /// ends with it, so they would never come back (PandaCode's list).
    static let sessionBoundTools = "ScheduleWakeup,Monitor,CronCreate"
    /// Keeps the `luna` mod out of this one process (verified on 2.1.308):
    /// terminal sessions keep it, sessions Luna runs need none.
    static let withoutMod = #"{"enabledPlugins":{"luna@luna":false}}"#

    /// `denied`: the session's own deny rules on top (Git's agents: no merge,
    /// close, review or `gh api`), in Claude Code's rule syntax. They ride in
    /// the one comma-separated `--disallowedTools` (verified on 2.1.308: a
    /// scoped `Bash(… *)` rule there denies, a bare name removes the tool),
    /// and block in every permission mode, over any allow rule the user has.
    static func arguments(resume: String?, permissionMode: String, model: String?, effort: String? = nil,
                          mcpConfig: String? = nil, denied: [String] = []) -> [String] {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--include-partial-messages", "--replay-user-messages",
                    "--permission-mode", permissionMode, "--disallowedTools=\(disallowed(denied))",
                    // Permission checks come on stdout as `can_use_tool`, answered on stdin.
                    "--permission-prompt-tool", "stdio",
                    // No hook in a session Luna runs: the stream says everything (PandaCode's way).
                    "--settings", withoutMod]
        // Full access must be allowed at launch for the mode to be taken (PandaCode passes both).
        if permissionMode == "bypassPermissions" { args.append("--allow-dangerously-skip-permissions") }
        if let resume { args += ["--resume", resume] }
        if let model, model != "default" { args += ["--model", model] }
        if let effort, effort != "default" { args += ["--effort", effort] }
        // Luna's own tools, from its MCP server for this run (`LunaMCPHost`).
        if let mcpConfig { args += ["--mcp-config", mcpConfig] }
        return args
    }

    /// The `--disallowedTools` list: the session-bound tools, then the
    /// session's rules. A rule with a comma would split in two, so none is taken.
    static func disallowed(_ denied: [String]) -> String {
        ([sessionBoundTools] + denied.filter { !$0.contains(",") && !$0.isEmpty }).joined(separator: ",")
    }

    /// A tool call as a record: what it is and, for an edit, the change.
    static func record(id: String, tool: String, input: [String: Any]) -> ToolRecord {
        let path = input["file_path"] as? String ?? input["path"] as? String ?? ""
        let name = URL(fileURLWithPath: path).lastPathComponent
        // A row shown before its input arrived: the tool's name alone.
        if input.isEmpty { return ToolRecord(id: id, kind: kind(of: tool), label: tool, detail: "") }
        switch tool {
        case "Bash":
            let command = input["command"] as? String ?? ""
            return ToolRecord(id: id, kind: .command, label: "Run · \(command.prefix(60))", detail: command)
        case "Edit":
            let old = input["old_string"] as? String ?? "", new = input["new_string"] as? String ?? ""
            return ToolRecord(id: id, kind: .edit, label: "Edit · \(name)", detail: path, diff: Diff.lines(old: old, new: new),
                              write: .replace(old: old, new: new, all: input["replace_all"] as? Bool ?? false))
        case "Write":
            let content = input["content"] as? String ?? ""
            return ToolRecord(id: id, kind: .edit, label: "Write · \(name)", detail: path,
                              diff: Diff.lines(old: "", new: content), write: .whole(content))
        case "ExitPlanMode":
            // The plan file's path when the CLI names it; the plan itself always.
            return ToolRecord(id: id, kind: .other, label: "Plan", detail: input["planFilePath"] as? String ?? "",
                              write: (input["plan"] as? String).map(DocWrite.plan))
        case "mcp__luna__plan_write":
            return ToolRecord(id: id, kind: .other, label: "Plan", detail: "", write: (input["markdown"] as? String).map(DocWrite.plan))
        case "TodoWrite":
            let todos = input["todos"] as? [[String: Any]] ?? []
            let list = todos.map { "- [\($0["status"] as? String == "completed" ? "x" : " ")] \($0["content"] as? String ?? "")\n" }.joined()
            return ToolRecord(id: id, kind: .other, label: "Tasks · \(todos.count)", detail: "", write: .tasks(list))
        case "Read":
            return ToolRecord(id: id, kind: .read, label: "Read · \(name)", detail: path)
        case "Agent", "Task":
            let what = input["description"] as? String ?? input["subagent_type"] as? String ?? ""
            return ToolRecord(id: id, kind: .other, label: what.isEmpty ? "Agent" : "Agent · \(what.prefix(60))",
                              detail: input["prompt"] as? String ?? "")
        default:
            let detail = input["pattern"] as? String ?? input["query"] as? String ?? input["command"] as? String ?? path
            return ToolRecord(id: id, kind: .other, label: detail.isEmpty ? tool : "\(tool) · \(detail.prefix(60))", detail: detail)
        }
    }

    static func kind(of tool: String) -> ToolRecord.Kind {
        switch tool {
        case "Bash": .command
        case "Edit", "Write": .edit
        case "Read": .read
        default: .other
        }
    }
}
