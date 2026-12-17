import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// For later (Labs: Session tools): a question put off keeps its place and
/// its agent waiting. Nothing is answered, dropped or reordered; only the
/// notch stays shut when it comes up. In `HeldReplyTests`' serialized suite,
/// since it holds `HookServer.shared`'s queue.
extension HeldReplyTests {
    private func question(_ session: String, _ text: String) -> [String: Any] {
        ["session_id": session, "cwd": "/tmp/demo", "tool_name": "AskUserQuestion",
         "tool_input": ["questions": [["question": text, "header": "H", "options": [["label": "Yes"], ["label": "No"]]]]]]
    }

    private func cleanLater() {
        HookServer.shared.releaseAllHeldReplies()
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        IslandState.shared.pendingQuestion = nil
        IslandState.shared.pendingApproval = nil
    }

    @Test func forLaterAnswersNothingAndKeepsItsPlace() {
        cleanLater()
        let sent = Sent()
        let reply = HookServer.Reply.stream(HookServer.StreamReply { sent.add($0) })
        HookServer.shared.processPermissionRequest(reply: reply, payload: question("fl1", "First?"))
        HookServer.shared.processPermissionRequest(reply: .stream(HookServer.StreamReply { _ in }), payload: question("fl2", "Second?"))
        let held = HookServer.shared.held
        let second = held.questions[1].id
        HookServer.shared.markForLater(second)
        #expect(held.later == [second])
        #expect(held.questions.map(\.sessionId) == ["fl1", "fl2"], "the queue's order is untouched")
        #expect(sent.all.isEmpty, "nothing answered")
        HookServer.shared.markForLater("not held")
        #expect(held.later == [second], "only a held question is marked")
        cleanLater()
        #expect(held.later.isEmpty, "gone with its question")
    }

    @Test func aQuestionForLaterDoesNotOpenTheNotchWhenItComesUp() {
        cleanLater()
        final class Count: @unchecked Sendable { var n = 0 }
        let opened = Count()
        let token = NotificationCenter.default.addObserver(forName: .hookExpand, object: nil, queue: nil) { _ in opened.n += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        HookServer.shared.processPermissionRequest(reply: .stream(HookServer.StreamReply { _ in }), payload: question("fl3", "First?"))
        HookServer.shared.processPermissionRequest(reply: .stream(HookServer.StreamReply { _ in }), payload: question("fl4", "Second?"))
        let second = HookServer.shared.held.questions[1].id
        HookServer.shared.markForLater(second)
        let before = opened.n
        HookServer.shared.answerQuestion("Yes")
        #expect(IslandState.shared.pendingQuestion?.sessionId == "fl4", "still the head, still counted")
        #expect(opened.n == before, "the notch stays shut")
        #expect(HookServer.shared.held.questions.count == 1)
        cleanLater()
    }
}
