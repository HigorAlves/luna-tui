import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A permission request from a session Luna runs arrives on its own stdout
/// (`can_use_tool`) and joins the same queue as the mod's: the same card,
/// the same click, the answer written back to its stdin. In `HeldReplyTests`'
/// serialized suite, since both hold `HookServer.shared`'s queue.
extension HeldReplyTests {
    /// What a stream reply was sent, decoded.
    final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var bodies: [[String: Any]] = []
        var all: [[String: Any]] { lock.withLock { bodies } }
        func add(_ json: String) {
            guard let body = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return }
            lock.withLock { bodies.append(body) }
        }
    }

    private func streamed() -> (HookServer.Reply, Sent) {
        let sent = Sent()
        return (.stream(HookServer.StreamReply { sent.add($0) }), sent)
    }

    private func clean() {
        HookServer.shared.releaseAllHeldReplies()
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        IslandState.shared.pendingQuestion = nil
        IslandState.shared.pendingApproval = nil
    }

    private static let suggestions: [[String: Any]] = [
        ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test"]], "behavior": "allow", "destination": "localSettings"]]

    private func bash(_ session: String) -> [String: Any] {
        ["session_id": session, "cwd": "/tmp/demo", "tool_name": "Bash", "tool_input": ["command": "npm test"],
         "permission_suggestions": Self.suggestions]
    }

    @Test func aStreamedApprovalIsTheSameCard() {
        clean()
        let (reply, sent) = streamed()
        HookServer.shared.processPermissionRequest(reply: reply, payload: bash("st1"))
        #expect(IslandState.shared.pendingApproval?.sessionId == "st1")
        #expect(IslandState.shared.pendingApproval?.command == "npm test")
        #expect(sent.all.isEmpty, "nothing goes back before the click")
        clean()
    }

    @Test func allowGoesBackWithTheInput() {
        clean()
        let (reply, sent) = streamed()
        HookServer.shared.processPermissionRequest(reply: reply, payload: bash("st1"))
        HookServer.shared.decide(.allow)
        let body = sent.all.first
        #expect(body?["behavior"] as? String == "allow")
        #expect((body?["updatedInput"] as? [String: Any])?["command"] as? String == "npm test")
        #expect(IslandState.shared.pendingApproval == nil)
        clean()
    }

    @Test func alwaysKeepsClaudesOwnSuggestion() {
        clean()
        let (reply, sent) = streamed()
        HookServer.shared.processPermissionRequest(reply: reply, payload: bash("st1"))
        HookServer.shared.decide(.always)
        let rules = sent.all.first?["updatedPermissions"] as? [[String: Any]]
        #expect(rules?.first?["type"] as? String == "addRules")
        clean()
    }

    @Test func denyIsSaidAsSuch() {
        clean()
        let (reply, sent) = streamed()
        HookServer.shared.processPermissionRequest(reply: reply, payload: bash("st1"))
        HookServer.shared.decide(.deny)
        #expect(sent.all.first?["behavior"] as? String == "deny")
        #expect(sent.all.first?["message"] as? String == "Denied from Luna")
        clean()
    }

    @Test func aStreamedQuestionGoesBackWithItsAnswers() {
        clean()
        let (reply, sent) = streamed()
        HookServer.shared.processPermissionRequest(reply: reply, payload: [
            "session_id": "st2", "cwd": "/tmp/demo", "tool_name": "AskUserQuestion",
            "tool_input": ["questions": [["question": "Which colour?", "header": "Colour",
                                          "options": [["label": "Red"], ["label": "Blue"]]]]]])
        #expect(IslandState.shared.pendingQuestion?.sessionId == "st2")
        HookServer.shared.answerQuestion("Blue")
        let input = sent.all.first?["updatedInput"] as? [String: Any]
        #expect(sent.all.first?["behavior"] as? String == "allow")
        #expect((input?["answers"] as? [String: Any])?["Which colour?"] as? String == "Blue")
        clean()
    }

    @Test func aCancelledRequestLeavesWithoutAnAnswer() throws {
        clean()
        let (first, sentFirst) = streamed()
        let (second, _) = streamed()
        let token = HookServer.shared.processPermissionRequest(reply: first, payload: bash("st1"))
        HookServer.shared.processPermissionRequest(reply: second, payload: bash("st3"))
        HookServer.shared.cancelStream(try #require(token))
        #expect(IslandState.shared.pendingApproval?.sessionId == "st3", "the next one takes the card")
        #expect(sentFirst.all.isEmpty, "Claude withdrew it: nothing to say")
        clean()
    }

    @Test func releasingAStreamedRequestDeniesIt() {
        clean()
        let (reply, sent) = streamed()
        HookServer.shared.processPermissionRequest(reply: reply, payload: bash("st1"))
        HookServer.shared.releaseAllHeldReplies()
        #expect(sent.all.first?["behavior"] as? String == "deny", "a stream request is never left unanswered")
        clean()
    }

    @Test func aCodexRequestShowsItsCardWithoutASessionPill() {
        clean()
        let (reply, sent) = streamed()
        HookServer.shared.processPermissionRequest(reply: reply, payload: [
            "session_id": "thread-1", "cwd": "/tmp/demo", "agent": "codex", "tool_name": "Bash", "tool_input": ["command": "ls"]])
        #expect(IslandState.shared.pendingApproval?.sessionId == "thread-1")
        #expect(!IslandState.shared.tasks.contains { $0.id == HookServer.taskId(forSession: "thread-1") }, "tasks stay Claude Code sessions")
        HookServer.shared.decide(.allow)
        #expect(sent.all.first?["behavior"] as? String == "allow")
        clean()
    }
}
