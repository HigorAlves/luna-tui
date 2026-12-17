import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// Shapes from `codex app-server generate-json-schema` (Codex CLI 0.162.1, v2).
struct CodexProtocolTests {
    @Test func theHandshakeNamesLuna() {
        #expect((CodexProtocol.initializeParams["clientInfo"] as? [String: Any])?["name"] as? String == "luna")
    }

    @Test func aThreadStartsInTheFolderAndAsksBeforeCommands() {
        let p = CodexProtocol.threadStartParams(cwd: URL(fileURLWithPath: "/work"), model: nil)
        #expect(p["cwd"] as? String == "/work" && p["approvalPolicy"] as? String == "on-request" && p["sandbox"] as? String == "workspace-write")
        #expect(p["model"] == nil)
        #expect(CodexProtocol.threadStartParams(cwd: URL(fileURLWithPath: "/work"), model: "gpt-6-luna")["model"] as? String == "gpt-6-luna")
        #expect(CodexProtocol.threadResumeParams(threadId: "t")["threadId"] as? String == "t")
    }

    @Test func aTurnIsOneTextInputWithItsSandbox() {
        let p = CodexProtocol.turnStartParams(threadId: "t", text: "hello", model: "gpt-6-luna", sandbox: "workspace-write", skill: nil)
        #expect(p["threadId"] as? String == "t" && p["model"] as? String == "gpt-6-luna")
        let input = p["input"] as? [[String: Any]]
        #expect(input?.count == 1 && input?.first?["type"] as? String == "text" && input?.first?["text"] as? String == "hello")
        #expect((p["sandboxPolicy"] as? [String: Any])?["type"] as? String == "workspaceWrite")
        let ro = CodexProtocol.turnStartParams(threadId: "t", text: "x", model: nil, sandbox: "read-only", skill: nil)
        #expect(ro["model"] == nil && (ro["sandboxPolicy"] as? [String: Any])?["type"] as? String == "readOnly")
        #expect(ro["effort"] == nil)
        #expect(CodexProtocol.turnStartParams(threadId: "t", text: "x", model: nil, sandbox: "read-only", skill: nil, effort: "high")["effort"] as? String == "high")
        #expect(CodexProtocol.turnInterruptParams(threadId: "t", turnId: "u") == ["threadId": "t", "turnId": "u"])
        #expect(CodexProtocol.modelListParams.isEmpty && CodexProtocol.skillsListParams.isEmpty)
    }

    @Test func aSkillRidesAheadOfTheText() {
        let skill = AgentCommand(name: "review", description: "", isSkill: true, path: "/s/review")
        let p = CodexProtocol.turnStartParams(threadId: "t", text: "do it", model: nil, sandbox: "workspace-write", skill: skill)
        let input = p["input"] as? [[String: Any]]
        #expect(input?.count == 2)
        #expect(input?.first?["type"] as? String == "skill" && input?.first?["name"] as? String == "review" && input?.first?["path"] as? String == "/s/review")
        #expect(input?.last?["type"] as? String == "text" && input?.last?["text"] as? String == "do it")
    }

    @Test func notificationsBecomeEvents() {
        #expect(CodexProtocol.events(.notification(method: "thread/started", params: ["thread": ["id": "t1"]])) == [.started(sessionId: "t1")])
        #expect(CodexProtocol.events(.notification(method: "item/agentMessage/delta", params: ["delta": "hi"])) == [.textDelta("hi")])
        #expect(CodexProtocol.events(.notification(method: "item/completed", params: ["item": ["type": "agentMessage", "id": "i", "text": "hi!"]])) == [.message("hi!")])
        let started = CodexProtocol.events(.notification(method: "item/started", params: ["item": ["type": "commandExecution", "id": "c1", "command": "npm test", "status": "inProgress"]]))
        #expect(started == [.toolStarted(ToolRecord(id: "c1", kind: .command, label: "Run · npm test", detail: "npm test"))])
        let done = CodexProtocol.events(.notification(method: "item/completed", params: ["item": ["type": "commandExecution", "id": "c1", "command": "npm test", "aggregatedOutput": "ok\n", "exitCode": 0]]))
        #expect(done == [.toolFinished(id: "c1", output: "ok\n", isError: false)])
        let failed = CodexProtocol.events(.notification(method: "item/completed", params: ["item": ["type": "commandExecution", "id": "c2", "command": "false", "aggregatedOutput": "", "exitCode": 1]]))
        #expect(failed == [.toolFinished(id: "c2", output: "", isError: true)])
        let diff = "@@ -1 +1 @@\n-hello\n+goodbye"
        let change = CodexProtocol.events(.notification(method: "item/completed", params: ["item": ["type": "fileChange", "id": "f1", "changes": [["path": "/w/a.txt", "kind": "update", "diff": .string(diff)]]]]))
        #expect(change == [.toolStarted(ToolRecord(id: "f1", kind: .edit, label: "Edit · a.txt", detail: "/w/a.txt", diff: Diff.lines(unified: diff))),
                           .toolFinished(id: "f1", output: "", isError: false)])
        #expect(CodexProtocol.events(.notification(method: "item/completed", params: ["item": ["type": "reasoning"]])) == [])
        #expect(CodexProtocol.events(.notification(method: "turn/completed", params: ["turn": ["id": "u", "status": "completed", "durationMs": 1200]])) == [.turnEnded(TurnSummary(durationMs: 1200))])
        #expect(CodexProtocol.events(.notification(method: "turn/completed", params: ["turn": ["id": "u", "status": "failed", "error": ["message": "quota"]]])) == [.failed("quota")])
        #expect(CodexProtocol.events(.notification(method: "thread/tokenUsage/updated", params: [:])) == [])
    }

    @Test func theModelListBecomesModels() {
        let result: [String: JSONValue] = ["data": [["id": "gpt-6-luna", "displayName": "GPT 6 Luna", "isDefault": true, "hidden": false],
                                                     ["id": "old", "displayName": "Old", "hidden": true]]]
        #expect(CodexProtocol.models(fromListResult: result) == [AgentModel(id: "gpt-6-luna", label: "GPT 6 Luna")])
    }

    @Test func theSkillListBecomesCommands() {
        let result: [String: JSONValue] = ["data": [["name": "review", "shortDescription": "Review a PR", "description": "long", "path": "/s/review", "enabled": true],
                                                     ["name": "off", "description": "x", "path": "/s/off", "enabled": false],
                                                     ["name": "plain", "description": "Only the long one", "path": "/s/plain", "enabled": true]]]
        #expect(CodexProtocol.commands(fromSkillsResult: result) == [AgentCommand(name: "plain", description: "Only the long one", isSkill: true, path: "/s/plain"),
                                                                    AgentCommand(name: "review", description: "Review a PR", isSkill: true, path: "/s/review")])
    }

    /// Codex's approvals are `CodexStream`'s `CodexAsk`s, held on HookServer's
    /// one queue (`CodexAppServerTransportTests`): the protocol makes no second
    /// decision path out of them.
    @Test func serverRequestsAreNotThisProtocolsToAnswer() {
        let command = JSONRPC.Incoming.request(id: 9, method: "item/commandExecution/requestApproval", params: ["command": "rm -rf build", "reason": "cleans"])
        #expect(CodexProtocol.events(command).isEmpty)
        let file = JSONRPC.Incoming.request(id: 10, method: "item/fileChange/requestApproval", params: ["grantRoot": "/w"])
        #expect(CodexProtocol.events(file).isEmpty)
    }
}
