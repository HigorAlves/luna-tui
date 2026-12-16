import Foundation
import Testing
@testable import LunaMachine

/// What a gate would post: every part the machine posts is read, and a part that can't be read is
/// said, never taken for an empty one.
private func task(payload: String, gate: String = #""id":"g1","#) throws -> MachineTask {
    let json = #"{"id":"t1","title":"Review","state":"awaiting_ship","route":"review","waitingOnYou":true,"updatedAt":"x","gate":{\#(gate)"state":"awaiting_ship","requested":{"actions":[{"kind":"pr_review_post","target":"u","payload":\#(payload)}]}}}"#
    return try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8))
}

@Suite struct ReviewDraftTests {
    @Test func readsTheThreadRepliesAndEachCommentsSide() throws {
        let t = try task(payload: #"{"event":"COMMENT","body":"b","comments":[{"path":"a.rs","line":3,"side":"LEFT","body":"old","unsure":true}],"threadReplies":[{"threadId":"T1","body":"Fixed in abc.","resolve":true,"by":"decision","settled":"fixed","path":"a.rs","line":null},{"threadId":"T2","body":"Still open.","resolve":false,"by":"reviewer","path":"b.rs","line":9}]}"#)
        let review = try #require(t.gate?.review)
        #expect(t.gate?.id == "g1")
        #expect(review.comments.map(\.side) == ["LEFT"])
        #expect(review.comments.first?.unsure == true)
        #expect(review.threadReplies.map(\.threadId) == ["T1", "T2"])
        #expect(review.threadReplies.map(\.resolve) == [true, false])
        #expect(review.threadReplies.last?.path == "b.rs" && review.threadReplies.last?.line == 9)
        #expect(review.unreadable.isEmpty)
    }

    @Test func aPartThatCantBeReadIsSaidNeverEmptied() throws {
        let comments = try #require(try task(payload: #"{"event":"COMMENT","body":"b","comments":[{"path":"a.rs","line":"three","body":"x"}]}"#).gate?.review)
        #expect(comments.unreadable == ["line comments"])
        let replies = try #require(try task(payload: #"{"event":"COMMENT","body":"b","comments":[],"threadReplies":[{"body":"x"}]}"#).gate?.review)
        #expect(replies.unreadable == ["thread replies"])
        let verdict = try #require(try task(payload: #"{"event":"DISMISS","body":7,"comments":[]}"#).gate?.review)
        #expect(verdict.unreadable == ["verdict", "body"])
        let nothing = try #require(try task(payload: #""gone""#).gate?.review)
        #expect(nothing.unreadable == ["review"])
        // A gate stored without line comments or replies is whole.
        #expect(try task(payload: #"{"event":"APPROVE","body":""}"#).gate?.review?.unreadable == [])
    }

    @Test func aGateWhoseActionsCantBeReadIsSaidToo() throws {
        let json = #"{"id":"t1","title":"r","state":"awaiting_ship","route":"review","updatedAt":"x","gate":{"id":"g1","state":"awaiting_ship","requested":{"actions":[{"payload":{}}]}}}"#
        #expect(try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8)).gate?.review?.unreadable == ["review"])
        let none = #"{"id":"t1","title":"r","state":"escalated","route":"ci_fix","updatedAt":"x","reason":"push failed","gate":{"id":"g2","state":"escalated","requested":{"reason":"push failed"}}}"#
        let stuck = try JSONDecoder().decode(MachineTask.self, from: Data(none.utf8))
        #expect(stuck.gate?.review == nil && stuck.reason == "push failed")
        #expect(stuck.isStuck && !stuck.isOver)
    }

    @Test func readsWhatAPostWasEscalatedAs() throws {
        let post = { (escalation: String, state: String) throws -> MachineTask in
            let json = #"{"id":"t1","title":"r","state":"\#(state)","resumeTo":"shipping","route":"review","updatedAt":"x","gate":{"id":"g1","state":"\#(state)","requested":{\#(escalation)"reason":"why"}}}"#
            return try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8))
        }
        let moved = try post(#""escalation":"head_moved","#, "escalated")
        #expect(moved.gate?.escalation == "head_moved" && moved.headMoved && moved.canReviewAgain && !moved.retryPostsReview)
        let failed = try post("", "escalated")
        #expect(!failed.headMoved && failed.canReviewAgain && failed.retryPostsReview)
        // A pause isn't sent back: only an escalation is.
        let paused = try post("", "paused_rate_limit")
        #expect(!paused.canReviewAgain && paused.retryPostsReview)
    }

    @Test func aGateThatCantBeReadAtAllIsSaid() throws {
        let json = #"{"id":"t1","title":"r","state":"awaiting_ship","route":"review","updatedAt":"x","gate":{"id":"g1"}}"#
        #expect(try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8)).gate?.review?.unreadable == ["review"])
        let none = #"{"id":"t1","title":"r","state":"reviewing","route":"review","updatedAt":"x","gate":null}"#
        #expect(try JSONDecoder().decode(MachineTask.self, from: Data(none.utf8)).gate == nil)
    }
}
