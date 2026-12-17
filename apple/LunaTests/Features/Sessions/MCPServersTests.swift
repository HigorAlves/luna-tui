import Foundation
import Testing
@testable import Luna

/// Settings → MCP servers, pure: what the CLIs' configs and the last sessions say, the commands Add and Remove run, and
/// what a server switched off for Luna's sessions becomes.
struct MCPServersTests {
    typealias M = MCPServers

    private let claudeConfig = Data(#"""
    {"mcpServers":{"mobbin":{"type":"http","url":"https://mcp.mobbin.com/mcp"},"tool":{"command":"npx","args":["-y","x"]}},
     "projects":{"/Users/me/Developer/work":{"mcpServers":{"atlassian":{"type":"http","url":"https://mcp.atlassian.com/v2/mcp"}}},
                 "/Users/me/Developer/empty":{}}}
    """#.utf8)

    @Test func claudesConfigIsReadByScope() {
        let servers = M.claude(config: claudeConfig)
        #expect(servers.map(\.name) == ["mobbin", "tool", "atlassian"])
        #expect(servers[0].source == .user && servers[0].transport == "http" && servers[0].target == "mcp.mobbin.com")
        #expect(servers[1].transport == "stdio" && servers[1].target == "npx -y x")
        #expect(servers[2].source == .local("/Users/me/Developer/work"))
        #expect(M.claude(config: Data("nope".utf8)).isEmpty)
    }

    @Test func codexsListIsRead() {
        let json = Data(#"[{"name":"datagrip","enabled":true,"transport":{"type":"streamable_http","url":"http://127.0.0.1:64402/stream"},"auth_status":"unknown"},{"name":"gh","enabled":false,"transport":{"type":"stdio","command":"gh-mcp","args":["serve"]},"auth_status":"not_logged_in"}]"#.utf8)
        let servers = M.codex(list: json)
        #expect(servers.map(\.name) == ["datagrip", "gh"])
        #expect(servers[0].transport == "http" && servers[0].target == "127.0.0.1:64402" && servers[0].engine == .codex)
        #expect(servers[1].transport == "stdio" && servers[1].status == .needsSignIn)
    }

    @Test func whatSessionsReportedGivesTheStatusAndAddsPluginsAndLuna() {
        let configured = M.claude(config: claudeConfig)
        let reported = [SessionDetails.Server(name: "mobbin", status: "connected", tools: 4),
                        SessionDetails.Server(name: "atlassian", status: "needs-auth", tools: 0),
                        SessionDetails.Server(name: "plugin:atlassian:atlassian", status: "connected", tools: 27),
                        SessionDetails.Server(name: "luna", status: "connected", tools: 14),
                        SessionDetails.Server(name: "shared", status: "failed", tools: 0)]
        let all = M.merged(configured, reported: reported)
        #expect(all.first { $0.name == "mobbin" }?.status == .connected(tools: 4))
        #expect(all.first { $0.name == "atlassian" && $0.source == .local("/Users/me/Developer/work") }?.status == .needsSignIn)
        #expect(all.first { $0.name == "tool" }?.status == .unknown, "no session said")
        #expect(all.first { $0.name == "plugin:atlassian:atlassian" }?.source == .plugin("atlassian"))
        #expect(all.first { $0.name == "luna" }?.source == .luna)
        #expect(all.first { $0.name == "shared" }?.source == .projectFile)
    }

    @Test func addRunsTheCLIsOwnCommand() {
        #expect(M.addArguments(.claudeCode, name: "atlassian", url: "https://mcp.atlassian.com/v2/mcp", scope: .user)
                == ["mcp", "add", "--transport", "http", "--scope", "user", "atlassian", "https://mcp.atlassian.com/v2/mcp"])
        #expect(M.addArguments(.claudeCode, name: "x", command: ["npx", "-y", "srv"], env: ["K": "v"], scope: .local)
                == ["mcp", "add", "--scope", "local", "-e", "K=v", "x", "--", "npx", "-y", "srv"])
        #expect(M.addArguments(.claudeCode, name: "h", url: "https://h/mcp", headers: ["X-Key": "a b"], scope: .project)
                == ["mcp", "add", "--transport", "http", "--scope", "project", "-H", "X-Key: a b", "h", "https://h/mcp"])
        #expect(M.addArguments(.codex, name: "github", url: "https://api.githubcopilot.com/mcp/", scope: .user)
                == ["mcp", "add", "github", "--url", "https://api.githubcopilot.com/mcp/"])
        #expect(M.addArguments(.codex, name: "x", command: ["srv"], env: ["K": "v"], scope: .user)
                == ["mcp", "add", "x", "--env", "K=v", "--", "srv"])
        #expect(M.shown(["mcp", "add", "-H", "X-Key: a b", "h"], tool: "claude") == "claude mcp add -H 'X-Key: a b' h")
    }

    @Test func removeIsOnlyForWhatIsYoursOrTheProjects() throws {
        let user = try #require(M.claude(config: claudeConfig).first)
        #expect(M.removeArguments(user) == ["mcp", "remove", "--scope", "user", "mobbin"])
        let local = try #require(M.claude(config: claudeConfig).last)
        #expect(M.removeArguments(local) == ["mcp", "remove", "--scope", "local", "atlassian"] && M.folder(of: local)?.path == "/Users/me/Developer/work")
        let plugin = M.merged([], reported: [SessionDetails.Server(name: "plugin:a:a", status: "connected", tools: 1)])[0]
        #expect(M.removeArguments(plugin) == nil, "a plugin's goes with its plugin")
        #expect(M.removeArguments(M.Server(name: "luna", engine: .claudeCode, source: .luna)) == nil)
        #expect(M.removeArguments(M.Server(name: "gh", engine: .codex, source: .user)) == ["mcp", "remove", "gh"])
    }

    @Test func aServerSwitchedOffIsKeptFromLunasSessionsOnly() {
        #expect(M.disallowed(["datagrip", "plugin:a:b"]) == ["mcp__datagrip", "mcp__plugin_a_b"])
        #expect(M.codexOff(["datagrip"]) == ["mcp_servers.datagrip.enabled": false])
        #expect(M.disallowed([]).isEmpty)
        #expect(!M.canSwitch(M.Server(name: "luna", engine: .claudeCode, source: .luna)), "Session tools decides Luna's own")
    }

    @Test func thePresetsAreAtlassianAndGitHub() {
        #expect(M.presets.map(\.name) == ["atlassian", "github"])
        #expect(M.presets[0].url == "https://mcp.atlassian.com/v2/mcp" && M.presets[1].url == "https://api.githubcopilot.com/mcp/")
    }

    @Test func aCodexThreadCarriesTheServersSwitchedOff() throws {
        let p = CodexFrames.threadStart(cwd: URL(fileURLWithPath: "/r"), model: nil, mode: "default", effort: nil, mcpConfig: nil,
                                        mcpOff: M.codexOff(["datagrip"]))
        let config = try #require(p["config"] as? [String: Any])
        #expect(config["mcp_servers.datagrip.enabled"] as? Bool == false)
        let defaults = try #require(UserDefaults(suiteName: "mcp-off-\(UUID().uuidString)"))
        MCPServersOff.set("datagrip", off: true, .codex, defaults: defaults)
        MCPServersOff.set("wrike", off: true, .codex, defaults: defaults)
        MCPServersOff.set("wrike", off: false, .codex, defaults: defaults)
        #expect(MCPServersOff.read(.codex, defaults: defaults) == ["datagrip"] && MCPServersOff.read(.claudeCode, defaults: defaults).isEmpty)
    }
}
