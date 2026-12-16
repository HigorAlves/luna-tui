import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Session tab, fuller (Labs: Session tools): what a Claude run's own
/// start message says (`system/init`) and what fills its context
/// (`get_context_usage`), shapes read from Claude Code 2.1.330's own schema.
struct SessionDetailsTests {
    private let initFrame: [String: Any] = [
        "type": "system", "subtype": "init", "session_id": "s-1", "cwd": "/w/luna-notch",
        "claude_code_version": "2.1.330", "model": "claude-opus-5-5", "permissionMode": "default",
        "tools": ["Bash", "Read", "Edit", "mcp__linear__create_issue", "mcp__linear__list_issues", "mcp__luna__notify",
                  "mcp__my_server__ping"],
        "mcp_servers": [["name": "linear", "status": "connected"], ["name": "luna", "status": "connected"],
                        ["name": "sentry", "status": "needs-auth"], ["name": "my.server", "status": "connected"],
                        ["name": "down", "status": "failed"]],
        "slash_commands": ["compact", "review", "tdd"],
        "skills": ["tdd", "swiftui-best-practices", "graphify"],
        "plugins": [["name": "orc", "path": "/p/orc"], ["name": "legal", "path": "/p/legal"]],
        "output_style": "default",
    ]

    @Test func theInitFrameSaysVersionServersToolsAndSkills() throws {
        let d = try #require(SessionDetails.claude(initFrame))
        #expect(d.version == "2.1.330")
        #expect(d.servers.map(\.name) == ["linear", "luna", "sentry", "my.server", "down"])
        #expect(d.servers.map(\.tools) == [2, 1, 0, 1, 0], "MCP tools counted per server, its name as Claude writes it in a tool's")
        #expect(d.servers.map(\.words) == ["2 tools", "1 tool", "needs sign-in", "1 tool", "failed"])
        #expect(d.servers.map(\.failed) == [false, false, true, false, true])
        #expect(d.builtInTools == 3)
        #expect(d.skills == ["tdd", "swiftui-best-practices", "graphify"])
        #expect(d.plugins == ["orc", "legal"])
        #expect(d.commands == ["compact", "review", "tdd"])
        #expect(d.skillsLine == "3 skills · 2 plugins")
        #expect(SessionDetails.claude(["type": "system", "subtype": "status"]) == nil)
        #expect(SessionDetails.claude(["type": "system", "subtype": "init", "session_id": "s"])?.servers == [], "an older CLI: what it says")
    }

    private let usage: [String: Any] = [
        "categories": [
            ["name": "System prompt", "tokens": 18_000, "id": "system_prompt", "kind": "used", "color": "promptBorder"],
            ["name": "System tools", "tokens": 30_000, "id": "system_tools", "kind": "used", "color": "inactive"],
            ["name": "Custom agents", "tokens": 6_000, "id": "custom_agents", "kind": "used", "color": "permission"],
            ["name": "Skills", "tokens": 5_000, "id": "skills", "kind": "used", "color": "warning"],
            ["name": "MCP tools", "tokens": 20_000, "id": "mcp_tools", "kind": "used", "color": "cyan"],
            ["name": "MCP server instructions", "tokens": 2_000, "id": "mcp_instructions", "kind": "used", "color": "green"],
            ["name": "MCP tools (deferred)", "tokens": 50_000, "id": "mcp_tools_deferred", "kind": "deferred", "isDeferred": true, "color": "inactive"],
            ["name": "Memory files", "tokens": 9_000, "id": "memory_files", "kind": "used", "color": "claude"],
            ["name": "Messages", "tokens": 290_000, "id": "messages", "kind": "used", "color": "purple"],
            ["name": "Autocompact buffer", "tokens": 45_000, "id": "autocompact_buffer", "kind": "buffer", "color": "inactive"],
            ["name": "Free space", "tokens": 575_000, "id": "free_space", "kind": "free", "color": "promptBorder"],
        ],
        "totalTokens": 380_000, "maxTokens": 1_000_000, "rawMaxTokens": 1_000_000, "percentage": 38,
        "model": "claude-opus-5-5",
        "memoryFiles": [["path": "/Users/me/.claude/CLAUDE.md", "type": "User", "tokens": 1_200],
                        ["path": "/w/luna-notch/CLAUDE.md", "type": "Project", "tokens": 7_800]],
        "mcpTools": [["name": "mcp__linear__create_issue", "serverName": "linear", "tokens": 900]],
    ]

    @Test func theContextReplyMapsOntoTheSixRows() throws {
        let c = try #require(ContextBreakdown.claude(usage))
        #expect(c.rows.map(\.kind) == [.systemPrompt, .tools, .mcpTools, .memory, .messages, .free])
        #expect(c.rows.map(\.label) == ["System prompt", "Tools", "MCP tools", "Memory files", "Messages", "Free"])
        #expect(c.rows.map(\.tokens) == [18_000, 41_000, 22_000, 9_000, 290_000, 620_000],
                "tools take agents and skills; MCP its instructions; free the compaction reserve; deferred rows are out of the window")
        #expect(c.used == 380_000 && c.window == 1_000_000 && c.percent == 38)
        #expect(c.headline == "380K of 1M")
        #expect(c.memoryFiles.map(\.path) == ["/Users/me/.claude/CLAUDE.md", "/w/luna-notch/CLAUDE.md"])
        #expect(c.memoryFiles.map(\.tokens) == [1_200, 7_800])
        #expect(ContextBreakdown.claude(["categories": "nope"]) == nil)
    }

    @Test func aCategoryWithoutItsIdIsReadByName() throws {
        let old: [String: Any] = ["categories": [["name": "System prompt", "tokens": 1_000], ["name": "Messages", "tokens": 2_000],
                                                 ["name": "Free space", "tokens": 7_000]],
                                  "totalTokens": 3_000, "maxTokens": 10_000, "percentage": 30]
        let c = try #require(ContextBreakdown.claude(old))
        #expect(c.rows.map(\.tokens) == [1_000, 0, 0, 0, 2_000, 7_000])
    }

    @Test func codexHasMessagesAndFreeOnly() {
        let c = ContextBreakdown.codex(used: 120_000, window: 400_000)
        #expect(c.rows.map(\.kind) == [.messages, .free])
        #expect(c.rows.map(\.tokens) == [120_000, 280_000])
        #expect(c.percent == 30)
        #expect(c.memoryFiles.isEmpty)
    }

    @Test func tokensAreSaidShort() {
        #expect(ContextBreakdown.short(18_000) == "18K")
        #expect(ContextBreakdown.short(1_000_000) == "1M")
        #expect(ContextBreakdown.short(1_500_000) == "1.5M")
        #expect(ContextBreakdown.short(950) == "950")
        #expect(ContextBreakdown.short(1_200) == "1.2K")
    }

    @Test func claudeAsksForItsCountOnlyWhenToldTo() throws {
        var quiet = ClaudeProtocol(prompt: "hi", sessionId: nil)
        let step = try quiet.receive(initFrame)
        #expect(step.events.contains { if case .details(let d) = $0 { d.version == "2.1.330" } else { false } })
        #expect(step.writes.isEmpty, "off the flag nothing more is asked")

        var asking = ClaudeProtocol(prompt: "hi", sessionId: nil)
        asking.asksContext = true
        let ask = try #require(try asking.receive(initFrame).writes.first)
        #expect(ask.subtype == "get_context_usage")
        #expect((ask.json["request"] as? [String: Any])?["detail"] as? String == "summary", "no per-category token-count calls")
        let id = try #require(ask.json["request_id"] as? String)
        let reply: [String: Any] = ["type": "control_response",
                                    "response": ["subtype": "success", "request_id": id, "response": usage]]
        let answered = try asking.receive(reply)
        #expect(answered.events.contains { if case .context(let c) = $0 { c.percent == 38 } else { false } })
        let again = asking.contextUsage()
        #expect(again.subtype == "get_context_usage")
    }
}
