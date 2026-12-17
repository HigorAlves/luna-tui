import Foundation

/// A subagent as its parent's turn shows it: one row, riding on the `Agent`
/// call that started it.
struct SubagentSnapshot: Equatable, Sendable, Identifiable {
    enum Status: Equatable, Sendable { case running, done, failed }
    /// The `Agent` call's tool id: its frames carry it as `parent_tool_use_id`.
    let id: String
    var name: String
    var status: Status = .running
    /// What it says it is doing, from `task_progress`.
    var activity: String = ""
    /// The last thing it said, or its summary once done.
    var lastText: String = ""
    var tools: Int = 0
    var lastTool: String = ""
    /// Its own conversation (Labs: Session tools shows it): what it said and
    /// the tools it ran, oldest first, the newest `lineLimit` kept.
    var lines: [SubagentLine] = []

    /// As the thread caps its rows: the oldest go first.
    static let lineLimit = 200

    mutating func add(_ kind: SubagentLine.Kind, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lines.append(SubagentLine(kind: kind, text: String(text.prefix(ClaudeSubagents.textLimit))))
        if lines.count > Self.lineLimit { lines.removeFirst(lines.count - Self.lineLimit) }
    }
}

/// One line of a subagent's own conversation.
struct SubagentLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case text, tool }
    let kind: Kind
    let text: String
}

/// A session's subagents as the strip and their threads read them. Pure.
enum Subagents {
    /// Each subagent of the thread, with the call it runs under, in the thread's order.
    nonisolated static func all(_ messages: [AgentMessage]) -> [(record: ToolRecord, agent: SubagentSnapshot)] {
        messages.compactMap { m in m.tool.flatMap { t in t.subagent.map { (t, $0) } } }
    }

    nonisolated static func find(_ id: String, in messages: [AgentMessage]) -> (record: ToolRecord, agent: SubagentSnapshot)? {
        all(messages).first { $0.agent.id == id }
    }

    /// "3 subagents · 2 running", "2 subagents · finished, 1 failed"; nil with none.
    nonisolated static func summary(_ agents: [SubagentSnapshot]) -> String? {
        guard !agents.isEmpty else { return nil }
        let running = agents.filter { $0.status == .running }.count
        let failed = agents.filter { $0.status == .failed }.count
        let head = "\(agents.count) subagent\(agents.count == 1 ? "" : "s")"
        if running > 0 { return head + " · \(running) running" }
        return head + " · finished" + (failed > 0 ? ", \(failed) failed" : "")
    }
}

/// Subagents of one run, from the `Agent` call, its `task_*` frames and its
/// own frames (PandaCode's `subagents.rs`). Pure; part of `ClaudeProtocol`.
struct ClaudeSubagents {
    /// A subagent's last text is kept up to this many bytes.
    static let textLimit = 32 << 10
    /// At most this many are followed in a run.
    static let limit = 64

    private var rows: [String: SubagentSnapshot] = [:]
    /// Background tasks Claude still runs in this process, by task id.
    private(set) var running: Set<String> = []

    func isAgent(_ tool: String) -> Bool { tool == "Agent" || tool == "Task" }

    /// The `Agent` call: a new row.
    mutating func called(id: String, input: [String: Any]) -> SubagentSnapshot? {
        guard rows[id] == nil, rows.count < Self.limit else { return nil }
        let name = input["description"] as? String ?? input["subagent_type"] as? String ?? "Agent"
        let row = SubagentSnapshot(id: id, name: name)
        rows[id] = row
        return row
    }

    /// One of its own frames.
    mutating func frame(_ frame: [String: Any], parent: String) -> SubagentSnapshot? {
        guard var row = rows[parent], frame["type"] as? String == "assistant" else { return nil }
        for block in (frame["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text":
                row.lastText = Self.cut(block["text"] as? String ?? "")
                row.add(.text, row.lastText)
            case "tool_use":
                row.tools += 1; row.lastTool = block["name"] as? String ?? ""
                row.add(.tool, Self.toolLine(row.lastTool, block["input"] as? [String: Any] ?? [:]))
            default: continue
            }
        }
        rows[parent] = row
        return row
    }

    /// `task_started`, `task_progress`, `task_notification`.
    mutating func task(_ frame: [String: Any]) -> SubagentSnapshot? {
        let subtype = frame["subtype"] as? String ?? ""
        if let task = frame["task_id"] as? String {
            if subtype == "task_started" { running.insert(task) }
            if subtype == "task_notification" { running.remove(task) }
        }
        guard let id = frame["tool_use_id"] as? String, var row = rows[id] else { return nil }
        switch subtype {
        case "task_progress":
            if let doing = frame["description"] as? String { row.activity = doing }
            if let used = (frame["usage"] as? [String: Any])?["tool_uses"] as? Int { row.tools = used }
            if let tool = frame["last_tool_name"] as? String { row.lastTool = tool }
        case "task_notification":
            row.status = frame["status"] as? String == "completed" ? .done : .failed
            if let summary = frame["summary"] as? String { row.lastText = Self.cut(summary) }
        default:
            break
        }
        rows[id] = row
        return row
    }

    /// "Read · HookRoutingTests.swift", "Grep · cancelHeld": the tool and the first thing it names.
    static func toolLine(_ name: String, _ input: [String: Any]) -> String {
        for key in ["file_path", "path", "command", "pattern", "query", "url", "description"] {
            guard let value = input[key] as? String, !value.isEmpty else { continue }
            let shown = key.hasSuffix("path") ? URL(filePath: value).lastPathComponent : String(value.prefix(80))
            return "\(name) · \(shown)"
        }
        return name
    }

    private static func cut(_ text: String) -> String {
        guard text.utf8.count > textLimit else { return text }
        return String(decoding: Array(text.utf8.prefix(textLimit)), as: UTF8.self)
    }
}
