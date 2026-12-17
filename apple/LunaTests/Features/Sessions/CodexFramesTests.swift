import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// What Luna asks of Codex, PandaCode's way: the policy re-sent every turn,
/// effort checked against the model, Luna's tools in `config`. Shapes from
/// `codex app-server generate-json-schema`, 0.164.0.
struct CodexFramesTests {
    private func json(_ line: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
    }

    @Test func initializeOptsIntoTheExperimentalAPI() {
        let p = CodexFrames.initializeParams
        #expect((p["capabilities"] as? [String: Any])?["experimentalApi"] as? Bool == true)
        #expect((p["clientInfo"] as? [String: Any])?["name"] as? String == "luna")
    }

    @Test func eachModeIsAPolicy() {
        let cwd = URL(fileURLWithPath: "/w")
        let standard = CodexFrames.policy("workspace-write", cwd: cwd)
        #expect(standard.approvalPolicy == "on-request" && standard.reviewer == "user" && standard.sandbox == "workspace-write")
        #expect(standard.sandboxPolicy["type"] as? String == "workspaceWrite")
        #expect(standard.sandboxPolicy["writableRoots"] as? [String] == ["/w"] && standard.sandboxPolicy["networkAccess"] as? Bool == false)
        let review = CodexFrames.policy("auto-review", cwd: cwd)
        #expect(review.reviewer == "auto_review" && review.sandbox == "workspace-write")
        let read = CodexFrames.policy("read-only", cwd: cwd)
        #expect(read.approvalPolicy == "never" && read.sandboxPolicy["type"] as? String == "readOnly")
    }

    @Test func aThreadStartsAndResumesWithTheSamePolicy() {
        let cwd = URL(fileURLWithPath: "/w")
        let start = CodexFrames.threadStart(cwd: cwd, model: "gpt-6-luna", mode: "workspace-write", effort: "high", mcpConfig: nil)
        #expect(start["approvalPolicy"] as? String == "on-request" && start["sandbox"] as? String == "workspace-write")
        #expect(start["model"] as? String == "gpt-6-luna")
        #expect((start["config"] as? [String: Any])?["model_reasoning_effort"] as? String == "high")
        let resume = CodexFrames.threadResume(threadId: "t1", cwd: cwd, model: nil, mode: "workspace-write", effort: nil, mcpConfig: nil)
        #expect(resume["threadId"] as? String == "t1" && resume["excludeTurns"] as? Bool == true)
        #expect(resume["approvalPolicy"] as? String == "on-request" && resume["model"] == nil, "the default model is the CLI's: no field")
    }

    @Test func lunasToolsRideInConfigUnderADottedKey() {
        let host: [String: Any] = ["url": "http://127.0.0.1:1/mcp", "token": "tok"]
        let start = CodexFrames.threadStart(cwd: URL(fileURLWithPath: "/w"), model: nil, mode: "workspace-write", effort: nil,
                                            mcpConfig: (url: host["url"] as! String, token: "tok"))
        let luna = (start["config"] as? [String: Any])?["mcp_servers.luna"] as? [String: Any]
        #expect(luna?["url"] as? String == "http://127.0.0.1:1/mcp" && luna?["enabled"] as? Bool == true)
        #expect((luna?["http_headers"] as? [String: String])?["Authorization"] == "Bearer tok")
    }

    @Test func everyTurnCarriesThePolicy() {
        let turn = CodexFrames.turnStart(threadId: "t1", text: "go", skill: nil, model: nil, effort: "low",
                                         mode: "read-only", cwd: URL(fileURLWithPath: "/w"))
        #expect(turn["approvalPolicy"] as? String == "never" && turn["approvalsReviewer"] as? String == "user")
        #expect((turn["sandboxPolicy"] as? [String: Any])?["type"] as? String == "readOnly")
        #expect(turn["effort"] as? String == "low")
        let input = turn["input"] as? [[String: Any]]
        #expect(input?.last?["text"] as? String == "go" && input?.last?["text_elements"] is [Any])
    }

    @Test func aSteerNamesTheTurnItJoins() {
        let steer = CodexFrames.turnSteer(threadId: "t1", turnId: "u1", text: "also this")
        #expect(steer["expectedTurnId"] as? String == "u1" && (steer["input"] as? [[String: Any]])?.first?["text"] as? String == "also this")
    }

    @Test func theModelListCarriesEfforts() {
        let result = JSONValue.wrap(["nextCursor": NSNull(), "data": [
            ["id": "gpt-6-luna", "model": "gpt-6-luna", "displayName": "GPT-6-Luna", "hidden": false, "isDefault": true,
             "defaultReasoningEffort": "medium",
             "supportedReasoningEfforts": [["reasoningEffort": "low", "description": "Fast"], ["reasoningEffort": "high", "description": "Deep"]]],
            ["id": "secret", "displayName": "Secret", "hidden": true]]])
        let page = CodexFrames.models(fromListResult: result)
        #expect(page.models == [AgentModel(id: "gpt-6-luna", label: "GPT-6-Luna", efforts: ["low", "high"])])
        #expect(page.next == nil)
        #expect(CodexFrames.modelListParams(cursor: "c2")["cursor"] as? String == "c2")
        #expect(CodexFrames.modelListParams(cursor: nil)["limit"] as? Int == 100)
    }

    @Test func anEffortTheModelDoesNotTakeIsRefusedBeforeTheTurn() {
        let model = AgentModel(id: "m", label: "M", efforts: ["low", "medium"])
        #expect(CodexFrames.effortProblem("high", model: model) != nil)
        #expect(CodexFrames.effortProblem("low", model: model) == nil)
        #expect(CodexFrames.effortProblem(nil, model: model) == nil)
        #expect(CodexFrames.effortProblem("high", model: nil) == nil, "unknown model: Codex decides")
    }

    @Test func fullAccessIsTheDangerSandboxAndNoPrompts() {
        let full = CodexFrames.policy("full-access", cwd: URL(fileURLWithPath: "/w"))
        #expect(full.approvalPolicy == "never" && full.sandbox == "danger-full-access" && full.sandboxPolicy["type"] as? String == "dangerFullAccess")
    }

    @Test func compactAndReviewAreCodexsOwnRequests() {
        #expect(CodexFrames.command("/compact", threadId: "t")?.method == "thread/compact/start")
        let review = CodexFrames.command("/review", threadId: "t")
        #expect(review?.method == "review/start" && (review?.params["target"] as? [String: Any])?["type"] as? String == "uncommittedChanges")
        #expect(review?.params["delivery"] as? String == "inline")
        let custom = CodexFrames.command("/review the error handling", threadId: "t")
        #expect((custom?.params["target"] as? [String: Any])?["instructions"] as? String == "the error handling")
        #expect(CodexFrames.command("/reviewer", threadId: "t") == nil && CodexFrames.command("fix it", threadId: "t") == nil)
    }
}
