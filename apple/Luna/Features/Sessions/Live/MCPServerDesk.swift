import AppKit
import Foundation
import LunaRuntime
import Observation

/// Settings → MCP servers at work: the CLIs' configs read when the pane shows (Claude Code's ~/.claude.json, `codex mcp
/// list --json`), what the last session reported laid over them, and the CLI's own command run for Add, Remove and
/// Codex's sign-in, only from a click, after it was shown. Direct build only; nothing in the test host. Nothing of a
/// server's secrets is read: only names, types, hosts and commands.
@MainActor
@Observable
final class MCPServerDesk {
    private(set) var servers: [AgentKind: [MCPServers.Server]] = [:]
    private(set) var isLoading = false
    /// The command running now, as shown.
    private(set) var running: String?
    /// What the last command said, when it failed.
    private(set) var problem: String?
    private(set) var off: [AgentKind: Set<String>] = [.claudeCode: MCPServersOff.read(.claudeCode), .codex: MCPServersOff.read(.codex)]

    /// Reads both CLIs' lists again, with what the last Claude session reported as it started.
    func load(reported: [SessionDetails.Server]) async {
        guard !HookServer.isTestHost else { return }
        isLoading = true
        defer { isLoading = false }
        let claudeConfig = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude.json")
        let configured = (try? Data(contentsOf: claudeConfig)).map(MCPServers.claude(config:)) ?? []
        servers[.claudeCode] = MCPServers.merged(configured, reported: reported)
        if let out = await run(.codex, ["mcp", "list", "--json"], cwd: nil, timeout: 20), out.exitCode == 0 {
            servers[.codex] = MCPServers.codex(list: Data(out.stdout.utf8))
        } else {
            servers[.codex] = []
        }
    }

    /// Runs a shown command; nil when it worked, else why not in the CLI's words.
    func perform(_ engine: AgentKind, _ args: [String], cwd: URL? = nil, reported: [SessionDetails.Server]) async -> String? {
        guard !HookServer.isTestHost else { return nil }
        running = MCPServers.shown(args, tool: engine.tool)
        defer { running = nil }
        guard let out = await run(engine, args, cwd: cwd, timeout: 60) else {
            problem = "\(engine.displayName) isn't installed where Luna can find it."
            return problem
        }
        guard out.exitCode == 0 else {
            let said = (out.stderr.isEmpty ? out.stdout : out.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            problem = said.isEmpty ? "It didn't work (exit \(out.exitCode))." : String(said.prefix(400))
            return problem
        }
        problem = nil
        await load(reported: reported)
        return nil
    }

    /// Off or on for Luna's sessions only: from the next turn.
    func setOff(_ name: String, _ engine: AgentKind, off isOff: Bool) {
        MCPServersOff.set(name, off: isOff, engine)
        off[engine] = MCPServersOff.read(engine)
    }

    /// Sign in by the CLI's own way: Codex's `codex mcp login`, Claude Code's /mcp in Terminal (it asks there, by OAuth).
    func signIn(_ server: MCPServers.Server, reported: [SessionDetails.Server]) async -> String? {
        guard !HookServer.isTestHost else { return nil }
        if server.engine == .codex { return await perform(.codex, ["mcp", "login", server.name], reported: reported) }
        let found = await LoginShell.locate(AgentKind.claudeCode.tool, fallbacks: AgentKind.claudeCode.fallbacks)
        guard let claude = found.url else { return "Claude Code isn't installed where Luna can find it." }
        let script = FileManager.default.temporaryDirectory.appending(path: "luna-mcp-sign-in.command")
        let folder = MCPServers.folder(of: server) ?? FileManager.default.homeDirectoryForCurrentUser
        let text = "#!/bin/zsh -l\ncd \(MCPServers.shown([folder.path], tool: "").dropFirst())\nexec \(MCPServers.shown(["/mcp"], tool: claude.path))\n"
        do {
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            return "Terminal couldn't be opened: \(error.localizedDescription)"
        }
        NSWorkspace.shared.open(script)
        return nil
    }

    private func run(_ engine: AgentKind, _ args: [String], cwd: URL?, timeout: TimeInterval) async -> LoginShell.Output? {
        let found = await LoginShell.locate(engine.tool, fallbacks: engine.fallbacks)
        guard let url = found.url else { return nil }
        return await LoginShell.run(url, args, path: found.path, timeout: timeout, cwd: cwd)
    }
}
