import Foundation

/// What a Claude run's own start message says about it (`system/init`), held
/// in memory for the inspector's Session tab (Labs: Session tools), pure:
/// Claude Code's version, its MCP servers and their tools, skills, plugins
/// and commands. Nothing is read from their config files. The shape is
/// Claude Code 2.1.330's own schema (docs/notch/AGENTS.md, 2026-11-30).
struct SessionDetails: Equatable, Sendable {
    struct Server: Equatable, Sendable, Identifiable {
        let name: String
        /// connected, failed, needs-auth, pending, disabled.
        let status: String
        /// Its tools in the run's list (`mcp__<server>__<tool>`).
        let tools: Int
        var id: String { name }

        var failed: Bool { status != "connected" && status != "pending" }

        var words: String {
            switch status {
            case "connected": "\(tools) tool\(tools == 1 ? "" : "s")"
            case "needs-auth": "needs sign-in"
            case "pending": "connecting"
            case "disabled": "off"
            default: status
            }
        }
    }

    var version: String?
    var servers: [Server] = []
    var builtInTools = 0
    var skills: [String] = []
    var plugins: [String] = []
    var commands: [String] = []

    var skillsLine: String {
        "\(skills.count) skill\(skills.count == 1 ? "" : "s") · \(plugins.count) plugin\(plugins.count == 1 ? "" : "s")"
    }

    /// A server's name as Claude writes it in its tools' names.
    static func toolPrefix(_ server: String) -> String {
        "mcp__" + String(server.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" }) + "__"
    }

    /// The `system/init` frame; nil for any other.
    static func claude(_ frame: [String: Any]) -> SessionDetails? {
        guard frame["type"] as? String == "system", frame["subtype"] as? String == "init" else { return nil }
        let tools = frame["tools"] as? [String] ?? []
        var d = SessionDetails()
        d.version = frame["claude_code_version"] as? String
        d.servers = (frame["mcp_servers"] as? [[String: Any]] ?? []).compactMap { s in
            guard let name = s["name"] as? String else { return nil }
            let prefix = toolPrefix(name)
            return Server(name: name, status: s["status"] as? String ?? "", tools: tools.filter { $0.hasPrefix(prefix) }.count)
        }
        d.builtInTools = tools.filter { !$0.hasPrefix("mcp__") }.count
        d.skills = frame["skills"] as? [String] ?? []
        d.plugins = (frame["plugins"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        d.commands = frame["slash_commands"] as? [String] ?? []
        return d
    }
}

/// What fills a session's context, in the Session tab's six rows: Claude
/// Code's own count (`get_context_usage`, its "summary" detail: no
/// token-count calls), or Codex's tokens (messages and free only).
struct ContextBreakdown: Equatable, Sendable {
    enum Kind: String, Sendable, CaseIterable { case systemPrompt, tools, mcpTools, memory, messages, free }

    struct Row: Equatable, Sendable, Identifiable {
        let kind: Kind
        let tokens: Int
        var id: Kind { kind }
        var label: String {
            switch kind {
            case .systemPrompt: "System prompt"
            case .tools: "Tools"
            case .mcpTools: "MCP tools"
            case .memory: "Memory files"
            case .messages: "Messages"
            case .free: "Free"
            }
        }
    }

    struct MemoryFile: Equatable, Sendable, Identifiable {
        let path: String
        let tokens: Int
        var id: String { path }
    }

    var rows: [Row]
    var used: Int
    var window: Int
    var percent: Int
    var memoryFiles: [MemoryFile] = []

    var headline: String { "\(Self.short(used)) of \(Self.short(window))" }

    /// "18K", "1.2K", "1M", "1.5M".
    static func short(_ n: Int) -> String {
        func trim(_ v: Double) -> String { v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v) }
        if n >= 1_000_000 { return trim(Double(n) / 1_000_000) + "M" }
        if n >= 10_000 { return "\(Int((Double(n) / 1_000).rounded()))K" }
        if n >= 1_000 { return trim(Double(n) / 1_000) + "K" }
        return "\(n)"
    }

    /// A category's row, by its id, else by its name as older CLIs wrote it.
    private static func kind(id: String?, name: String) -> Kind? {
        switch id ?? "" {
        case "system_prompt": return .systemPrompt
        case "system_tools", "custom_agents", "skills": return .tools
        case "mcp_tools", "mcp_instructions": return .mcpTools
        case "memory_files": return .memory
        case "messages": return .messages
        case "free_space", "autocompact_buffer", "compact_buffer": return .free
        case "": break
        default: return nil
        }
        switch name {
        case "System prompt": return .systemPrompt
        case "System tools", "Custom agents", "Skills": return .tools
        case "MCP tools", "MCP server instructions": return .mcpTools
        case "Memory files": return .memory
        case "Messages": return .messages
        case "Free space", "Autocompact buffer", "Compact buffer": return .free
        default: return nil
        }
    }

    /// The control reply's `response`.
    static func claude(_ r: [String: Any]) -> ContextBreakdown? {
        guard let categories = r["categories"] as? [[String: Any]] else { return nil }
        var tokens: [Kind: Int] = [:]
        for c in categories {
            // Deferred rows are tool schemas out of the window.
            if c["isDeferred"] as? Bool == true || c["kind"] as? String == "deferred" { continue }
            guard let name = c["name"] as? String, let k = kind(id: c["id"] as? String, name: name) else { continue }
            tokens[k, default: 0] += ModBridge.int(c["tokens"]) ?? 0
        }
        let window = ModBridge.int(r["maxTokens"]) ?? 0
        let used = ModBridge.int(r["totalTokens"]) ?? 0
        let percent = ModBridge.int(r["percentage"]) ?? (window > 0 ? used * 100 / window : 0)
        let files = (r["memoryFiles"] as? [[String: Any]] ?? []).compactMap { f -> MemoryFile? in
            guard let path = f["path"] as? String else { return nil }
            return MemoryFile(path: path, tokens: ModBridge.int(f["tokens"]) ?? 0)
        }
        return ContextBreakdown(rows: Kind.allCases.map { Row(kind: $0, tokens: tokens[$0] ?? 0) },
                                used: used, window: window, percent: percent, memoryFiles: files)
    }

    /// Codex says only what the thread holds and its window.
    static func codex(used: Int, window: Int) -> ContextBreakdown {
        ContextBreakdown(rows: [Row(kind: .messages, tokens: used), Row(kind: .free, tokens: max(0, window - used))],
                         used: used, window: window, percent: window > 0 ? used * 100 / window : 0)
    }
}
