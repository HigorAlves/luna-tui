import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// How a turn's `claude -p` is launched, and how a tool call reads as a row.
/// Lines first captured from 2.1.287 on 2026-10-14; the launch from 2.1.308.
struct ClaudeStreamTests {
    @Test func theArgumentsAskForTheStreamedMachineMode() {
        let args = ClaudeStream.arguments(resume: nil, permissionMode: "default", model: nil)
        #expect(args.starts(with: ["-p", "--input-format", "stream-json", "--output-format", "stream-json",
                                   "--verbose", "--include-partial-messages", "--replay-user-messages"]))
        #expect(args.contains("--permission-mode") && args.contains("default"))
        #expect(args.contains("--disallowedTools=ScheduleWakeup,Monitor,CronCreate"),
                "a turn's process ends with it: nothing may wait on the session")
        #expect(args.joined(separator: " ").contains("--permission-prompt-tool stdio"), "permission checks come on the stream")
        let flag = args.firstIndex(of: "--settings")
        let settings = flag.map { args[$0 + 1] }
        #expect(settings == #"{"enabledPlugins":{"luna@luna":false}}"#, "no hook in a session Luna runs")
        #expect(!args.contains("--resume") && !args.contains("--model"))
        let resumed = ClaudeStream.arguments(resume: "abc", permissionMode: "plan", model: "sonnet")
        #expect(resumed.contains("--resume") && resumed.contains("abc"))
        #expect(resumed.contains("--model") && resumed.contains("sonnet"))
        #expect(!ClaudeStream.arguments(resume: nil, permissionMode: "default", model: "default").contains("--model"),
                "the Default row means no flag")
        let effort = ClaudeStream.arguments(resume: nil, permissionMode: "default", model: nil, effort: "high")
        #expect(effort.contains("--effort") && effort.contains("high"))
        #expect(!ClaudeStream.arguments(resume: nil, permissionMode: "default", model: nil, effort: "default").contains("--effort"))
    }

    /// A session's deny rules ride in the one `--disallowedTools` (comma
    /// separated, verified on 2.1.308 with scoped `Bash(… *)` rules, in
    /// default and bypass modes alike). They are part of the arguments, and
    /// so of the key a warm spare is adopted on: a spare launched without
    /// them never serves a session that has them.
    @Test func aSessionsDenyRulesJoinTheDisallowedTools() {
        let plain = ClaudeStream.arguments(resume: nil, permissionMode: "default", model: nil)
        let denied = ClaudeStream.arguments(resume: nil, permissionMode: "default", model: nil, denied: ["Bash(gh api *)", "Edit"])
        #expect(denied.contains("--disallowedTools=ScheduleWakeup,Monitor,CronCreate,Bash(gh api *),Edit"))
        #expect(denied.filter { $0.hasPrefix("--disallowedTools") }.count == 1)
        #expect(plain != denied, "the warm pool's key differs")
        #expect(ClaudeStream.disallowed(["a,b", "", "Edit"]) == "ScheduleWakeup,Monitor,CronCreate,Edit", "a rule with a comma would split")
    }

    @Test func toolCallsBecomeRecords() {
        #expect(ClaudeStream.record(id: "toolu_01", tool: "Bash", input: ["command": "ls", "description": "List files"])
                == ToolRecord(id: "toolu_01", kind: .command, label: "Run · ls", detail: "ls"))
        #expect(ClaudeStream.record(id: "toolu_02", tool: "Edit", input: ["file_path": "/w/sample.txt", "old_string": "hello", "new_string": "goodbye"])
                == ToolRecord(id: "toolu_02", kind: .edit, label: "Edit · sample.txt", detail: "/w/sample.txt",
                              diff: Diff.lines(old: "hello", new: "goodbye"), write: .replace(old: "hello", new: "goodbye", all: false)))
        #expect(ClaudeStream.record(id: "toolu_03", tool: "Write", input: ["file_path": "/w/new.txt", "content": "one\ntwo"])
                == ToolRecord(id: "toolu_03", kind: .edit, label: "Write · new.txt", detail: "/w/new.txt",
                              diff: Diff.lines(old: "", new: "one\ntwo"), write: .whole("one\ntwo")))
        #expect(ClaudeStream.record(id: "toolu_04", tool: "Read", input: ["file_path": "/w/README.md"])
                == ToolRecord(id: "toolu_04", kind: .read, label: "Read · README.md", detail: "/w/README.md"))
        #expect(ClaudeStream.record(id: "toolu_05", tool: "Grep", input: ["pattern": "TODO"])
                == ToolRecord(id: "toolu_05", kind: .other, label: "Grep · TODO", detail: "TODO"))
        #expect(ClaudeStream.record(id: "toolu_06", tool: "Edit", input: [:])
                == ToolRecord(id: "toolu_06", kind: .edit, label: "Edit", detail: ""), "before its input: the name alone")
        #expect(ClaudeStream.record(id: "toolu_07", tool: "mcp__luna__notify", input: ["message": "hi"]).label == "mcp__luna__notify",
                "nothing to show beside the name: no dangling dot")
    }

    @Test func toolResultsFinishTheRecord() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let ok: [String: Any] = ["type": "user", "message": ["role": "user", "content": [
            ["tool_use_id": "toolu_01", "type": "tool_result", "content": "a\nb", "is_error": false]]]]
        #expect(try p.receive(ok).events == [.toolFinished(id: "toolu_01", output: "a\nb", isError: false)])
        let blocks: [String: Any] = ["type": "user", "message": ["role": "user", "content": [
            ["tool_use_id": "toolu_02", "type": "tool_result", "content": [["type": "text", "text": "done"]], "is_error": true]]]]
        #expect(try p.receive(blocks).events == [.toolFinished(id: "toolu_02", output: "done", isError: true)])
    }

    @Test func noiseIsNothing() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let noise: [[String: Any]] = [["type": "system", "subtype": "hook_started", "hook_name": "SessionStart:startup"],
                                      ["type": "stream_event", "event": ["type": "content_block_delta", "index": 0,
                                                                         "delta": ["type": "thinking_delta", "thinking": "hm"]]]]
        for frame in noise { #expect(try p.receive(frame).events.isEmpty) }
    }

    @Test func fullAccessIsAllowedAtLaunch() {
        #expect(ClaudeStream.arguments(resume: nil, permissionMode: "bypassPermissions", model: nil).contains("--allow-dangerously-skip-permissions"))
        #expect(!ClaudeStream.arguments(resume: nil, permissionMode: "default", model: nil).contains("--allow-dangerously-skip-permissions"))
    }
}
