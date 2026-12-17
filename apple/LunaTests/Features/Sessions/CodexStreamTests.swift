import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// Codex's app-server stream as `CodexStream` reads it, PandaCode's way:
/// the recorded turns in `CodexFixture` (0.164.0, 2026-10-29) and frames cut
/// to the schema's shapes.
struct CodexStreamTests {
    private func replay(_ text: String) -> (CodexStream, [CodexStep]) {
        var s = CodexStream(threadId: nil)
        let steps = CodexFixture.messages(text).map { s.receive($0) }
        return (s, steps)
    }

    private func note(_ method: String, _ params: [String: Any]) -> JSONRPC.Incoming {
        .notification(method: method, params: JSONValue.wrap(params))
    }

    @Test func theRecordedTurnReadsAsLunaShowsIt() throws {
        let (_, steps) = replay(CodexFixture.readTurn)
        let events = steps.flatMap(\.events)
        #expect(events.first == .started(sessionId: "01a18a9e-76c2-7c23-8573-c24dc2297b51"))
        let rows = events.compactMap { if case .toolStarted(let r) = $0 { r } else { nil } }
        #expect(rows.map(\.label) == ["Run · head -1 README.md"], "the shell's wrapper is not the command")
        #expect(events.contains { if case .toolFinished(_, let out, false, _) = $0 { out.contains("Lantern project") } else { false } })
        #expect(events.compactMap { if case .textDelta(let t) = $0 { t } else { nil } }.joined() == "Lantern")
        #expect(events.contains(.usage(usedTokens: 14173, contextWindow: nil)) || events.contains { if case .usage(14173, _) = $0 { true } else { false } },
                "the last request's tokens, not the thread's total")
        guard case .turnEnded = try #require(events.last) else { Issue.record("\(events.suffix(3))"); return }
        #expect(steps.last?.done == true && steps.dropLast().allSatisfy { !$0.done })
    }

    @Test func anApprovalIsHeldAndItsResolutionWithdrawsIt() throws {
        let (_, steps) = replay(CodexFixture.approvalTurn)
        let asks = steps.flatMap(\.asks)
        #expect(asks.count == 1 && asks.first?.id == 0 && asks.first?.kind == .command)
        let payload = try #require(asks.first?.payload(sessionId: "t", cwd: "/w"))
        #expect(payload["tool_name"] as? String == "Bash" && payload["agent"] as? String == "codex")
        #expect((payload["tool_input"] as? [String: Any])?["command"] as? String == "touch /tmp/luna-codex-probe && echo made")
        #expect((payload["tool_input"] as? [String: Any])?["cwd"] as? String == "/tmp/proj", "where it runs, for autopilot")
        #expect(steps.flatMap(\.withdrawn) == [0])
    }

    @Test func eachKindOfRequestIsAnsweredInCodexsWords() throws {
        var s = CodexStream(threadId: "t")
        let command = try #require(s.receive(.request(id: 4, method: "item/commandExecution/requestApproval",
                                                      params: JSONValue.wrap(["threadId": "t", "command": "ls"]))).asks.first)
        #expect(command.reply(["behavior": "allow"]).contains(#""decision":"accept""#))
        #expect(command.reply(["behavior": "allow", "updatedPermissions": [[:]]]).contains(#""decision":"acceptForSession""#))
        #expect(command.reply(["behavior": "deny", "message": "no"]).contains(#""decision":"decline""#))
        #expect(command.reply(["behavior": "deny"]).contains(#""id":4"#))

        let grant = try #require(s.receive(.request(id: 5, method: "item/permissions/requestApproval",
                                                    params: JSONValue.wrap(["threadId": "t", "reason": "Network", "permissions": ["network": ["enabled": true]]]))).asks.first)
        #expect(grant.kind == .permissions)
        #expect(grant.reply(["behavior": "allow"]).contains(#""scope":"turn""#) && grant.reply(["behavior": "allow"]).contains(#""network""#))
        #expect(grant.reply(["behavior": "deny"]).contains(#""permissions":{}"#))

        let question = try #require(s.receive(.request(id: 6, method: "item/tool/requestUserInput", params: JSONValue.wrap([
            "threadId": "t", "turnId": "u", "itemId": "i", "isBlocking": true,
            "questions": [["id": "q1", "header": "Colour", "question": "Which colour?", "isOther": true, "isSecret": false,
                           "options": [["label": "Red", "description": "Warm"], ["label": "Blue", "description": "Cool"]]]]]))).asks.first)
        #expect(question.kind == .question)
        let qs = (question.payload(sessionId: "t", cwd: "/w")["tool_input"] as? [String: Any])?["questions"] as? [[String: Any]]
        #expect(qs?.first?["question"] as? String == "Which colour?" && (qs?.first?["options"] as? [[String: Any]])?.count == 2)
        let answered = question.reply(["behavior": "allow", "updatedInput": ["answers": ["Which colour?": "Blue"]]])
        #expect(answered.contains(#""answers":{"q1":{"answers":["Blue"]}}"#))
        #expect(question.reply(["behavior": "deny"]).contains(#""answers":{}"#))
    }

    @Test func anotherThreadsFramesSayNothing() {
        var s = CodexStream(threadId: "mine")
        #expect(s.receive(note("item/agentMessage/delta", ["threadId": "other", "turnId": "t", "itemId": "m", "delta": "x"])).events.isEmpty)
        let asked = s.receive(.request(id: 7, method: "item/tool/call", params: JSONValue.wrap(["threadId": "other"])))
        #expect(asked.replies.first?.contains("-32601") == true || asked.replies.first?.contains("-32602") == true)
    }

    @Test func aRetryIsNotAFailure() {
        var s = CodexStream(threadId: "t")
        let retry = s.receive(note("error", ["threadId": "t", "willRetry": true, "error": ["message": "Reconnecting... 2/5"]]))
        #expect(retry.events.isEmpty)
        let failed = s.receive(note("error", ["threadId": "t", "willRetry": false, "error": ["message": "401 Unauthorized"]]))
        #expect(failed.events == [.failed("401 Unauthorized")])
    }

    @Test func aUsageLimitSaysWhenItLifts() {
        var s = CodexStream(threadId: "t")
        _ = s.receive(note("account/rateLimits/updated", ["rateLimits": ["primary": ["usedPercent": 100, "resetsAt": 1795919008],
                                                                          "secondary": ["usedPercent": 40, "resetsAt": 1795000000]]]))
        let hit = s.receive(note("error", ["threadId": "t", "willRetry": false,
                                           "error": ["message": "You've hit your usage limit.", "codexErrorInfo": "usageLimitExceeded"]]))
        #expect(hit.events.first == .limited(resetsAt: Date(timeIntervalSince1970: 1795919008)))
    }

    @Test func aMessageSnapshotSaysOnlyTheMissingTail() {
        var s = CodexStream(threadId: "t")
        _ = s.receive(note("item/started", ["threadId": "t", "item": ["type": "agentMessage", "id": "m1", "text": ""]]))
        _ = s.receive(note("item/agentMessage/delta", ["threadId": "t", "itemId": "m1", "delta": "Hel"]))
        let done = s.receive(note("item/completed", ["threadId": "t", "item": ["type": "agentMessage", "id": "m1", "text": "Hello"]]))
        #expect(done.events == [.textDelta("lo")])
    }

    @Test func otherItemsAreRowsToo() {
        var s = CodexStream(threadId: "t")
        let mcp = s.receive(note("item/started", ["threadId": "t", "item": ["type": "mcpToolCall", "id": "c1", "server": "luna", "tool": "notify"]]))
        #expect(mcp.events.first.map { if case .toolStarted(let r) = $0 { r.label } else { "" } } == "luna · notify")
        let done = s.receive(note("item/completed", ["threadId": "t", "item": ["type": "mcpToolCall", "id": "c1", "server": "luna", "tool": "notify",
                                                                              "result": ["content": [["type": "text", "text": "Shown in the notch."]]]]]))
        #expect(done.events == [.toolFinished(id: "c1", output: "Shown in the notch.", isError: false)])
        let compact = s.receive(note("item/started", ["threadId": "t", "item": ["type": "contextCompaction", "id": "k1"]]))
        #expect(compact.events == [.compacting])
        #expect(s.receive(note("item/completed", ["threadId": "t", "item": ["type": "contextCompaction", "id": "k1"]])).events == [.compacted])
    }

    @Test func aFailedTurnSaysWhy() {
        var s = CodexStream(threadId: "t")
        let end = s.receive(note("turn/completed", ["threadId": "t", "turn": ["id": "u", "status": "failed", "error": ["message": "boom"]]]))
        #expect(end.events == [.failed("boom")] && end.done)
    }

    @Test func aSteerIsDeliveredWhenItsMessageIsEchoed() {
        var s = CodexStream(threadId: "t")
        let id = UUID()
        s.steering("also this", id: id)
        func user(_ text: String) -> JSONRPC.Incoming {
            note("item/started", ["threadId": "t", "item": ["type": "userMessage", "id": UUID().uuidString,
                                                             "content": [["type": "text", "text": text, "text_elements": []]]]])
        }
        #expect(s.receive(user("the prompt")).events.isEmpty, "the prompt's own echo")
        #expect(s.receive(user("also this")).events == [.steer(id: id, delivered: true)])
        let other = UUID()
        s.steering("never echoed", id: other)
        #expect(s.undelivered() == [other])
    }

    @Test func lunasOwnToolsAreAcceptedAndOthersDeclined() {
        var s = CodexStream(threadId: "t")
        let ours = s.receive(.request(id: 3, method: "mcpServer/elicitation/request", params: JSONValue.wrap(
            ["threadId": "t", "serverName": "luna", "mode": "form", "message": "Allow notify?", "requestedSchema": ["type": "object", "properties": [:]]])))
        #expect(ours.replies.first?.contains(#""action":"accept""#) == true && ours.asks.isEmpty)
        let theirs = s.receive(.request(id: 4, method: "mcpServer/elicitation/request", params: JSONValue.wrap(
            ["threadId": "t", "serverName": "github", "mode": "form", "message": "Token?", "requestedSchema": [:]])))
        #expect(theirs.replies.isEmpty && theirs.forms.count == 1, "another server's request is the user's: a form")
    }

    @Test func aPermissionCardSaysWhatIsGranted() throws {
        var s = CodexStream(threadId: "t")
        let ask = try #require(s.receive(.request(id: 9, method: "item/permissions/requestApproval", params: JSONValue.wrap(
            ["threadId": "t", "reason": "Run the unit tests", "permissions": ["network": ["enabled": true], "fileSystem": ["write": ["/Users/me"]]]]))).asks.first)
        let shown = (ask.payload(sessionId: "t", cwd: "/w")["tool_input"] as? [String: Any])?["command"] as? String ?? ""
        #expect(shown.contains("Run the unit tests") && shown.contains("network") && shown.contains("/Users/me"),
                "the card shows the grant, not only the model's reason: \(shown)")
    }

    // MARK: - Subagents (collabAgentToolCall, 0.164.0 schema)

    private func spawn(_ status: String, states: [String: Any] = [:]) -> JSONRPC.Incoming {
        note(status == "inProgress" ? "item/started" : "item/completed", ["threadId": "t", "item": [
            "type": "collabAgentToolCall", "id": "c1", "tool": "spawnAgent", "status": status, "senderThreadId": "t",
            "receiverThreadIds": ["child"], "prompt": "Read README and report its first word", "agentsStates": states]])
    }

    private func rows(_ step: CodexStep) -> [SubagentSnapshot] {
        step.events.compactMap { if case .subagent(let s) = $0 { s } else { nil } }
    }

    @Test func aSpawnedAgentIsARowUnderItsCall() {
        var s = CodexStream(threadId: "t")
        let start = s.receive(spawn("inProgress"))
        #expect(start.events.contains { if case .toolStarted(let r) = $0 { r.id == "c1" && r.label.hasPrefix("Agent · Read README") } else { false } })
        #expect(rows(start).first?.status == .running && rows(start).first?.name == "Read README and report its first word")
    }

    @Test func theChildsOwnFramesFillTheRowNotTheThread() {
        var s = CodexStream(threadId: "t")
        _ = s.receive(spawn("inProgress"))
        _ = s.receive(note("thread/started", ["thread": ["id": "child", "source": ["subAgent": ["thread_spawn": ["parent_thread_id": "t", "depth": 1, "agent_nickname": "Scout"]]]]]))
        let tool = s.receive(note("item/started", ["threadId": "child", "turnId": "x", "item": ["type": "commandExecution", "id": "e1", "command": "/bin/zsh -lc 'head -1 README.md'"]]))
        #expect(!tool.events.contains { if case .toolStarted = $0 { true } else { false } }, "the child's tools are not the thread's")
        #expect(rows(tool).last?.tools == 1 && rows(tool).last?.name == "Scout")
        let said = s.receive(note("item/completed", ["threadId": "child", "turnId": "x", "item": ["type": "agentMessage", "id": "m", "text": "Lantern"]]))
        #expect(rows(said).last?.lastText == "Lantern" && !said.events.contains { if case .textDelta = $0 { true } else { false } })
    }

    @Test func theAgentsStateSaysHowItEnded() {
        var s = CodexStream(threadId: "t")
        _ = s.receive(spawn("inProgress"))
        let done = s.receive(spawn("completed", states: ["child": ["status": "completed", "message": "Lantern"]]))
        #expect(rows(done).last?.status == .done && rows(done).last?.lastText == "Lantern")
        var f = CodexStream(threadId: "t")
        _ = f.receive(spawn("inProgress"))
        #expect(rows(f.receive(spawn("failed", states: ["child": ["status": "errored", "message": "boom"]]))).last?.status == .failed)
    }

    /// Recorded from Codex 0.164.0 (gpt-6-luna), 2026-10-30: a subagent is
    /// reported as `subAgentActivity` items; its own frames stay in its thread.
    @Test func aSubagentActivityIsARowFromStartToEnd() {
        var s = CodexStream(threadId: "t")
        let started = s.receive(note("item/started", ["threadId": "t", "item": [
            "type": "subAgentActivity", "id": "call_3c43", "kind": "started", "agentThreadId": "child-1", "agentPath": "/root/readme_word", "model": "gpt-6-luna"]]))
        #expect(started.events.contains { if case .toolStarted(let r) = $0 { r.id == "call_3c43" && r.label == "Agent · readme_word" } else { false } })
        #expect(rows(started).first?.status == .running)
        #expect(s.receive(note("item/completed", ["threadId": "t", "item": [
            "type": "subAgentActivity", "id": "call_3c43", "kind": "started", "agentThreadId": "child-1", "agentPath": "/root/readme_word"]])).events.isEmpty,
                "the same activity again is not news")
        #expect(s.receive(note("item/started", ["threadId": "t", "item": [
            "type": "subAgentActivity", "id": "i2", "kind": "interacted", "agentThreadId": "child-1"]])).events.isEmpty, "spoken to, still working")
        let ended = s.receive(note("item/started", ["threadId": "t", "item": [
            "type": "subAgentActivity", "id": "subagent-completed-x", "kind": "completed", "agentThreadId": "child-1", "agentPath": "/root/readme_word"]]))
        #expect(rows(ended).last?.status == .done && rows(ended).last?.id == "call_3c43")
        #expect(ended.events.contains(.toolFinished(id: "call_3c43", output: "", isError: false)))
    }

    /// Recorded from a real `/review` (0.164.0, 2026-10-30): `turn/started` named
    /// another id than the one its items and its end carried.
    @Test func aReviewsItemsAreKeptUnderTheTurnItAnsweredWith() {
        var s = CodexStream(threadId: "t")
        s.began(turn: "d599b7")
        _ = s.receive(note("turn/started", ["threadId": "t", "turn": ["id": "a63b49"]]))
        let answer = s.receive(note("item/completed", ["threadId": "t", "turnId": "d599b7", "item": ["type": "agentMessage", "id": "m", "text": "No typos found."]]))
        #expect(answer.events == [.textDelta("No typos found.")])
        #expect(s.receive(note("item/completed", ["threadId": "t", "turnId": "elsewhere", "item": ["type": "agentMessage", "id": "n", "text": "x"]])).events.isEmpty)
        #expect(s.turnId == "d599b7", "steer and interrupt name the turn our request started")
    }
}
