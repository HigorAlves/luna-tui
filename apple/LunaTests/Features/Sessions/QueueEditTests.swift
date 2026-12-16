import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Follow-ups waiting for the next turn: moved, merged, kept in order.
struct QueueEditTests {
    private let a = UUID(), b = UUID(), c = UUID()

    @Test func aFollowUpMovesWithinTheQueue() {
        #expect(QueueEdit.moved([a, b, c], c, by: -1) == [a, c, b])
        #expect(QueueEdit.moved([a, b, c], a, by: -5) == [a, b, c], "kept inside it")
        #expect(QueueEdit.moved([a, b, c], a, by: 9) == [b, c, a])
        #expect(QueueEdit.moved([a, b], UUID(), by: 1) == [a, b])
    }

    @Test func theThreadShowsTheQueuesOrder() {
        let done = AgentMessage(role: .assistant, text: "ok")
        let ma = AgentMessage(role: .user, text: "a", waiting: .queued, id: a)
        let mb = AgentMessage(role: .user, text: "b", waiting: .queued, id: b)
        let out = QueueEdit.reordered([done, ma, mb], queue: [b, a])
        #expect(out.map(\.text) == ["ok", "b", "a"])
    }

    @Test func twoFollowUpsMergeIntoOne() {
        #expect(QueueEdit.merged("fix the test ", "\nand the lint") == "fix the test\n\nand the lint")
        #expect(QueueEdit.next([a, b, c], after: b) == c)
        #expect(QueueEdit.next([a, b, c], after: c) == nil)
    }
}
