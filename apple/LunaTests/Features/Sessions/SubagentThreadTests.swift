import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// Each subagent's own conversation (Labs: Session tools, pin 24): what it
/// said and the tools it ran, kept per subagent and capped like the thread;
/// the strip above the composer sums them.
struct SubagentThreadTests {
    private let call: [String: Any] = ["type": "assistant", "parent_tool_use_id": NSNull(), "message": ["id": "m1", "content": [
        ["type": "tool_use", "id": "toolu_A", "name": "Agent", "input": ["description": "Find the hook tests", "prompt": "Find them"]]]]]

    private func child(_ content: [[String: Any]]) -> [String: Any] {
        ["type": "assistant", "parent_tool_use_id": "toolu_A", "message": ["id": "c1", "content": content]]
    }

    private func last(_ events: [AgentEvent]) -> SubagentSnapshot? {
        events.compactMap { if case .subagent(let s) = $0 { s } else { nil } }.last
    }

    @Test func claudesSubagentKeepsItsOwnTextAndTools() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(call)
        _ = try p.receive(child([["type": "tool_use", "id": "t1", "name": "Read", "input": ["file_path": "/w/HookRoutingTests.swift"]]]))
        _ = try p.receive(child([["type": "tool_use", "id": "t2", "name": "Grep", "input": ["pattern": "cancelHeld"]]]))
        let said = try #require(last(try p.receive(child([["type": "text", "text": "Found 3 suites."]])).events))
        #expect(said.lines == [SubagentLine(kind: .tool, text: "Read · HookRoutingTests.swift"),
                               SubagentLine(kind: .tool, text: "Grep · cancelHeld"),
                               SubagentLine(kind: .text, text: "Found 3 suites.")])
    }

    @Test func itsConversationIsCappedLikeTheThread() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(call)
        var row: SubagentSnapshot?
        for i in 0..<(SubagentSnapshot.lineLimit + 5) {
            row = last(try p.receive(child([["type": "text", "text": "line \(i)"]])).events)
        }
        #expect(row?.lines.count == SubagentSnapshot.lineLimit)
        #expect(row?.lines.last?.text == "line \(SubagentSnapshot.lineLimit + 4)", "the newest kept")
        #expect(row?.lines.first?.text == "line 5")
    }

    @Test func codexsChildKeepsItsOwnToo() {
        var s = CodexStream(threadId: "t")
        func note(_ method: String, _ p: [String: Any]) -> JSONRPC.Incoming {
            .notification(method: method, params: JSONValue.wrap(p))
        }
        _ = s.receive(note("item/started", ["threadId": "t", "item": [
            "type": "collabAgentToolCall", "id": "c1", "tool": "spawnAgent", "status": "inProgress", "senderThreadId": "t",
            "receiverThreadIds": ["child"], "prompt": "Read README"]]))
        _ = s.receive(note("item/started", ["threadId": "child", "turnId": "x", "item": ["type": "commandExecution", "id": "e1", "command": "/bin/zsh -lc 'head -1 README.md'"]]))
        let said = s.receive(note("item/completed", ["threadId": "child", "turnId": "x", "item": ["type": "agentMessage", "id": "m", "text": "Lantern"]]))
        let row = said.events.compactMap { if case .subagent(let r) = $0 { r } else { nil } }.last
        #expect(row?.lines.map(\.kind) == [.tool, .text])
        #expect(row?.lines.last?.text == "Lantern")
    }

    @Test func theStripSumsThem() {
        func agent(_ id: String, _ status: SubagentSnapshot.Status) -> SubagentSnapshot {
            var s = SubagentSnapshot(id: id, name: id); s.status = status; return s
        }
        #expect(Subagents.summary([]) == nil)
        #expect(Subagents.summary([agent("a", .running), agent("b", .done), agent("c", .running)]) == "3 subagents · 2 running")
        #expect(Subagents.summary([agent("a", .done)]) == "1 subagent · finished")
        #expect(Subagents.summary([agent("a", .done), agent("b", .failed)]) == "2 subagents · finished, 1 failed")
    }

    @Test func theThreadsSubagentsInOrder() {
        var first = ToolRecord(id: "a", kind: .other, label: "Agent · A", detail: "")
        first.subagent = SubagentSnapshot(id: "a", name: "A")
        var second = ToolRecord(id: "b", kind: .other, label: "Agent · B", detail: "")
        second.subagent = SubagentSnapshot(id: "b", name: "B")
        let msgs = [AgentMessage(role: .tool, text: "", tool: first), AgentMessage(role: .assistant, text: "x"),
                    AgentMessage(role: .tool, text: "", tool: second)]
        #expect(Subagents.all(msgs).map(\.agent.id) == ["a", "b"])
        #expect(Subagents.find("b", in: msgs)?.record.label == "Agent · B")
    }
}
