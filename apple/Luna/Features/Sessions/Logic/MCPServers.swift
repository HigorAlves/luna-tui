import Foundation

// MARK: - MCPServers
// Settings → MCP servers, pure: the servers the sessions Luna runs load, read from the CLIs' own configs (Claude Code's
// ~/.claude.json, `codex mcp list --json`) and what the last sessions reported as they started; the commands Add and
// Remove run (`claude mcp add|remove`, `codex mcp add|remove`, shown first, run on a click); and a server switched off for
// Luna's sessions only (Claude: its tools disallowed; Codex: `enabled = false` for the thread).

enum MCPServers {
    /// Where a server comes from.
    enum Source: Hashable, Sendable {
        /// Your user's config: every project.
        case user
        /// Your user's config, for one project (Claude Code's local scope), by its folder.
        case local(String)
        /// A session reported it and no config Luna reads has it: a project's .mcp.json.
        case projectFile
        /// A plugin's, by its plugin.
        case plugin(String)
        /// Luna's own, one per session.
        case luna
    }

    enum Status: Hashable, Sendable { case connected(tools: Int), needsSignIn, failed(String), unknown }

    struct Server: Identifiable, Hashable, Sendable {
        var name: String
        var engine: AgentKind
        var source: Source
        /// "http", "sse" or "stdio".
        var transport = ""
        /// Its host for a URL, its command line for stdio.
        var target = ""
        var status = Status.unknown
        var id: String { "\(engine.rawValue)|\(source)|\(name)" }
    }

    /// Where Add puts one: Claude Code's scopes; Codex has one config.
    enum Scope: String, CaseIterable, Sendable { case user, project, local }

    struct Preset: Identifiable, Hashable, Sendable {
        let name: String
        let title: String
        let url: String
        let blurb: String
        var id: String { name }
    }

    static let presets = [
        Preset(name: "atlassian", title: "Atlassian", url: "https://mcp.atlassian.com/v2/mcp",
               blurb: "Jira and Confluence: read, search, create and comment, as you."),
        Preset(name: "github", title: "GitHub", url: "https://api.githubcopilot.com/mcp/",
               blurb: "Issues, pull requests and code on github.com, as you. Luna itself still reads GitHub through the Harness."),
    ]

    // MARK: Reading

    /// Claude Code's ~/.claude.json: your user's servers, then each project's local ones. Nothing else of it is read.
    static func claude(config data: Data) -> [Server] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var out = servers(root["mcpServers"], source: .user, engine: .claudeCode)
        let projects = (root["projects"] as? [String: Any]) ?? [:]
        for folder in projects.keys.sorted() {
            out += servers((projects[folder] as? [String: Any])?["mcpServers"], source: .local(folder), engine: .claudeCode)
        }
        return out
    }

    /// `codex mcp list --json`.
    static func codex(list data: Data) -> [Server] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let t = (item["transport"] as? [String: Any]) ?? [:]
            var s = Server(name: name, engine: .codex, source: .user)
            if let url = t["url"] as? String {
                s.transport = "http"; s.target = host(url)
            } else {
                s.transport = "stdio"; s.target = ([t["command"] as? String ?? ""] + ((t["args"] as? [String]) ?? [])).joined(separator: " ")
            }
            if item["auth_status"] as? String == "not_logged_in" { s.status = .needsSignIn }
            return s
        }
    }

    /// The configured ones with what the last sessions said of each, then the ones only a session knew of (plugins,
    /// Luna's own, a project's .mcp.json).
    static func merged(_ configured: [Server], reported: [SessionDetails.Server]) -> [Server] {
        var out = configured
        for r in reported {
            if let i = out.firstIndex(where: { $0.name == r.name }) {
                out[i].status = status(r)
                continue
            }
            let source: Source = r.name == "luna" ? .luna
                : r.name.hasPrefix("plugin:") ? .plugin(r.name.split(separator: ":").dropFirst().first.map(String.init) ?? r.name)
                : .projectFile
            var s = Server(name: r.name, engine: .claudeCode, source: source)
            s.status = status(r)
            out.append(s)
        }
        return out
    }

    /// Claude Code's word for a server at a session's start.
    static func status(_ r: SessionDetails.Server) -> Status {
        switch r.status {
        case "connected": .connected(tools: r.tools)
        case let s where s.contains("auth"): .needsSignIn
        case "failed": .failed("It didn't start")
        default: .unknown
        }
    }

    // MARK: The commands

    /// Add: the CLI's own arguments for a URL server.
    static func addArguments(_ engine: AgentKind, name: String, url: String, headers: [String: String] = [:], scope: Scope) -> [String] {
        if engine == .codex { return ["mcp", "add", name, "--url", url] }
        var args = ["mcp", "add", "--transport", "http", "--scope", scope.rawValue]
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) { args += ["-H", "\(k): \(v)"] }
        return args + [name, url]
    }

    /// Add: the CLI's own arguments for a command (stdio) server.
    static func addArguments(_ engine: AgentKind, name: String, command: [String], env: [String: String] = [:], scope: Scope) -> [String] {
        let pairs = env.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }
        if engine == .codex { return ["mcp", "add", name] + pairs.flatMap { ["--env", $0] } + ["--"] + command }
        return ["mcp", "add", "--scope", scope.rawValue] + pairs.flatMap { ["-e", $0] } + [name, "--"] + command
    }

    /// Remove: only what is yours or a project's; a plugin's goes with its plugin, Luna's with Session tools.
    static func removeArguments(_ s: Server) -> [String]? {
        if s.engine == .codex { return s.source == .user ? ["mcp", "remove", s.name] : nil }
        switch s.source {
        case .user: return ["mcp", "remove", "--scope", "user", s.name]
        case .local: return ["mcp", "remove", "--scope", "local", s.name]
        case .projectFile, .plugin, .luna: return nil
        }
    }

    /// The folder a local server's command runs in.
    static func folder(of s: Server) -> URL? { if case .local(let f) = s.source { URL(fileURLWithPath: f) } else { nil } }

    /// A command as it is shown: each argument quoted only when it needs it.
    static func shown(_ args: [String], tool: String) -> String {
        ([tool] + args.map { a in
            a.isEmpty || a.contains(where: { " '\"$`\\;&|<>()*?!#".contains($0) }) ? "'" + a.replacingOccurrences(of: "'", with: "'\\''") + "'" : a
        }).joined(separator: " ")
    }

    // MARK: Off in Luna's sessions

    /// Luna's own is Session tools': never switched here.
    static func canSwitch(_ s: Server) -> Bool { s.source != .luna }

    /// Claude Code: each server switched off, as the tool rule that removes all its tools.
    static func disallowed(_ off: Set<String>) -> [String] {
        off.sorted().map { String(SessionDetails.toolPrefix($0).dropLast(2)) }
    }

    /// Codex: each server switched off, for the thread's config.
    static func codexOff(_ off: Set<String>) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: off.map { ("mcp_servers.\($0).enabled", false) })
    }

    // MARK: -

    private static func servers(_ value: Any?, source: Source, engine: AgentKind) -> [Server] {
        guard let map = value as? [String: Any] else { return [] }
        return map.keys.sorted().map { name in
            let o = (map[name] as? [String: Any]) ?? [:]
            var s = Server(name: name, engine: engine, source: source)
            if let url = o["url"] as? String {
                s.transport = (o["type"] as? String) ?? "http"; s.target = host(url)
            } else {
                s.transport = "stdio"; s.target = ([o["command"] as? String ?? ""] + ((o["args"] as? [String]) ?? [])).joined(separator: " ")
            }
            return s
        }
    }

    private static func host(_ url: String) -> String {
        guard let c = URLComponents(string: url), let h = c.host else { return url }
        return c.port.map { "\(h):\($0)" } ?? h
    }
}
