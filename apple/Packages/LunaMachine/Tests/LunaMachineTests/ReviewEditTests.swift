import Foundation
import Testing
@testable import LunaMachine

/// The review a person edits before the gate posts it: only what changed is sent, and the edited
/// review is what is shown in full.
@Suite struct ReviewEditTests {
    static let draft = ReviewDraft(event: .comment, body: "Looks fine.", comments: [
        .init(path: "a.ts", line: 3, side: "RIGHT", body: "[Nit] rename", unsure: true),
        .init(path: "b.ts", line: 9, side: "LEFT", body: "[Suggestion] extract"),
    ], threadReplies: [.init(threadId: "T1", body: "Fixed.", resolve: true)])

    private func json(_ edits: ReviewEdits?) throws -> [String: Any] {
        let data = try JSONEncoder().encode(try #require(edits))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func anUntouchedDraftSendsNothing() {
        let e = ReviewEdit(Self.draft)
        #expect(!e.isEdited && e.edits == nil && e.review == Self.draft)
    }

    @Test func aChangedVerdictAndBodyAreTheOnlyPartsSent() throws {
        var e = ReviewEdit(Self.draft)
        e.setEvent(.requestChanges)
        e.setBody("Please fix.")
        let sent = try json(e.edits)
        #expect(sent["event"] as? String == "REQUEST_CHANGES" && sent["body"] as? String == "Please fix.")
        #expect(sent["comments"] == nil && sent["threadReplies"] == nil)
        #expect(e.isEdited)
    }

    @Test func aTextSetBackToTheDraftIsNotAnEdit() {
        var e = ReviewEdit(Self.draft)
        e.setBody("other"); e.setBody("Looks fine.")
        e.setComment(at: 0, "x"); e.setComment(at: 0, "[Nit] rename")
        e.setEvent(.approve); e.setEvent(.comment)
        #expect(!e.isEdited && e.edits == nil)
    }

    @Test func anEditedCommentSendsTheWholeListKeepingSidesAndPlaces() throws {
        var e = ReviewEdit(Self.draft)
        e.setComment(at: 1, "[Suggestion] extract it")
        let sent = try json(e.edits)
        let comments = try #require(sent["comments"] as? [[String: Any]])
        #expect(comments.count == 2)
        #expect(comments[0]["body"] as? String == "[Nit] rename" && comments[0]["side"] as? String == "RIGHT" && comments[0]["line"] as? Int == 3)
        #expect(comments[1]["body"] as? String == "[Suggestion] extract it" && comments[1]["side"] as? String == "LEFT" && comments[1]["path"] as? String == "b.ts")
        #expect(e.isEdited(commentAt: 1) && !e.isEdited(commentAt: 0))
        #expect(e.review.comments[1].body == "[Suggestion] extract it" && e.review.comments[1].side == "LEFT")
    }

    @Test func aRemovedCommentLeavesTheListAndCanComeBack() throws {
        var e = ReviewEdit(Self.draft)
        e.remove(commentAt: 0)
        #expect(e.review.comments.map(\.path) == ["b.ts"] && e.isRemoved(commentAt: 0))
        #expect(try (#require(json(e.edits)["comments"] as? [[String: Any]])).count == 1)
        e.restore(commentAt: 0)
        #expect(!e.isEdited && e.edits == nil)
    }

    @Test func removingEveryCommentSendsAnEmptyList() throws {
        var e = ReviewEdit(Self.draft)
        e.remove(commentAt: 0); e.remove(commentAt: 1)
        #expect(try (#require(json(e.edits)["comments"] as? [Any])).isEmpty)
    }

    @Test func restoreBringsBackEachPartAndAllOfThem() {
        var e = ReviewEdit(Self.draft)
        e.setBody("x"); e.setEvent(.approve); e.setComment(at: 0, "y")
        e.restoreBody()
        #expect(e.review.body == "Looks fine." && e.isEdited)
        e.restoreEvent(); e.restore(commentAt: 0)
        #expect(!e.isEdited)
        e.setBody("x"); e.remove(commentAt: 1)
        e.restoreAll()
        #expect(e.review == Self.draft)
    }

    @Test func theRepliesAreNeverChanged() {
        var e = ReviewEdit(Self.draft)
        e.setBody("x")
        #expect(e.review.threadReplies == Self.draft.threadReplies)
    }

    @Test func aDraftThatCantBeReadIsNotEditable() {
        var e = ReviewEdit(ReviewDraft(event: .unknown, body: "", comments: [], unreadable: ["verdict"]))
        #expect(!e.isEditable)
        e.setBody("x")
        #expect(!e.isEdited)
        #expect(ReviewEdit(Self.draft).isEditable)
    }

    @Test func anIndexOutsideTheCommentsChangesNothing() {
        var e = ReviewEdit(Self.draft)
        e.setComment(at: 7, "x"); e.remove(commentAt: -1)
        #expect(!e.isEdited)
    }

    @Test func theEditsRideOnTheDecisionOnlyWhenGiven() throws {
        var e = ReviewEdit(Self.draft)
        e.setBody("x")
        let with = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TicketGateDecision(.approved, gate: "g1", edits: e.edits))) as? [String: Any]
        #expect((with?["edits"] as? [String: Any])?["body"] as? String == "x" && with?["decision"] as? String == "approved")
        let without = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TicketGateDecision(.approved, gate: "g1"))) as? [String: Any]
        #expect(without?["edits"] == nil)
    }
}

@Suite struct ReviewSeverityTests {
    @Test func readsTheLeadingTagAndLeavesTheTextAlone() {
        #expect(ReviewSeverity.parse("[Suggestion] reduce this")?.kind == .suggestion)
        #expect(ReviewSeverity.parse("  [nit] spacing")?.kind == .nit)
        #expect(ReviewSeverity.parse("[BLOCKER] leaks a token")?.kind == .blocker)
        #expect(ReviewSeverity.parse("[Should fix] x")?.kind == .suggestion)
        #expect(ReviewSeverity.parse("[Question] why?")?.label == "Question")
        let body = "[Nit] keep [this] text"
        _ = ReviewSeverity.parse(body)
        #expect(body == "[Nit] keep [this] text")
    }

    @Test func aTagThatIsNotLeadingOrNotAWordIsNotATag() {
        #expect(ReviewSeverity.parse("see [Nit] later") == nil)
        #expect(ReviewSeverity.parse("[12] items") == nil)
        #expect(ReviewSeverity.parse("[] empty") == nil)
        #expect(ReviewSeverity.parse("[unclosed text") == nil)
        #expect(ReviewSeverity.parse("") == nil)
    }

    @Test func anUnknownWordKeepsItsOwnLabel() {
        let tag = ReviewSeverity.parse("[Praise] nice")
        #expect(tag?.kind == .other && tag?.label == "Praise")
    }
}

@Suite struct ReviewGateWordsTests {
    private func ticket(route: String, state: String = "awaiting_ship", payload: String = #"{"event":"COMMENT","body":"b"}"#) throws -> MachineTicket {
        let json = #"{"id":"t1","title":"R","state":"\#(state)","column":"ship","route":"\#(route)","waitingOnYou":true,"updatedAt":"x","gate":{"id":"g1","state":"\#(state)","requested":{"actions":[{"kind":"pr_review_post","target":"u","payload":\#(payload)}]}}}"#
        return try JSONDecoder().decode(MachineTicket.self, from: Data(json.utf8))
    }

    @Test func aReviewGateAsksToPostThisReview() throws {
        let t = try ticket(route: "review")
        #expect(TicketWords.postsReview(t) && TicketWords.question(t) == "Post this review?")
    }

    @Test func otherGatesKeepTheirWords() throws {
        let other = try ticket(route: "feature", payload: #"{"x":1}"#)
        #expect(!TicketWords.postsReview(other) && TicketWords.question(other) == "Ship this pull request?")
        #expect(try !TicketWords.postsReview(ticket(route: "review", state: "awaiting_approval")))
    }
}
