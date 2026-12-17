import AppKit
import Foundation
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// What the machine's card says it will post, and what a stuck task offers.
struct GitMachineCardTests {
    private let review = ReviewDraft(event: .comment, body: "b", comments: [.init(path: "a.rs", line: 3, side: "LEFT", body: "x")],
                                     threadReplies: [.init(threadId: "T1", body: "Fixed.", resolve: true, path: "a.rs", line: 3),
                                                     .init(threadId: "T2", body: "Still open.", resolve: false)])

    private func task(gate: String = "g1", body: String = "b", state: String = "awaiting_ship", waiting: Bool = true) throws -> MachineTask {
        let json = #"{"id":"t1","title":"r","state":"\#(state)","route":"review","waitingOnYou":\#(waiting),"updatedAt":"x","gate":{"id":"\#(gate)","state":"\#(state)","requested":{"actions":[{"kind":"pr_review_post","target":"u","payload":{"event":"APPROVE","body":"\#(body)","comments":[]}}]}}}"#
        return try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8))
    }

    @Test func theConfirmationNamesTheRepliesAndTheResolves() {
        #expect(GitMachineCard.repliesLine(review) == "2 thread replies, resolving 1")
        #expect(GitMachineCard.confirmMessage(review) == "GitHub records a comment review. With the body: 1 line comment and 2 thread replies, resolving 1. All as the Harness's sign-in.")
        let bare = ReviewDraft(event: .comment, body: "b", comments: [])
        #expect(GitMachineCard.confirmMessage(bare) == "GitHub records a comment review. With the body: no line comments. All as the Harness's sign-in.")
        #expect(GitMachineCard.place(review.comments[0].path, line: 3, side: "LEFT") == "a.rs:3 (old side)")
        #expect(GitMachineCard.place(nil, line: nil, side: nil) == "A thread on the pull request")
    }

    @Test func aReviewNotAllReadCantBePosted() {
        let broken = ReviewDraft(event: .comment, body: "b", comments: [], unreadable: ["line comments", "thread replies"])
        #expect(!GitMachineCard.canPost(broken) && GitMachineCard.canPost(review))
        #expect(GitMachineCard.unreadableLine(broken) == "Luna can't read this review's line comments and thread replies, so it won't post it. Post it from the Harness's board.")
    }

    @Test func aConfirmationUpWhenTheDraftChangesIsNoLongerCurrent() throws {
        let shown = try task()
        #expect(GitMachineCard.stillCurrent(shown, try task()))
        #expect(!GitMachineCard.stillCurrent(shown, try task(gate: "g2")))
        #expect(!GitMachineCard.stillCurrent(shown, try task(body: "another")))
        #expect(!GitMachineCard.stillCurrent(shown, try task(state: "reviewing", waiting: false)))
        #expect(!GitMachineCard.stillCurrent(shown, nil))
    }

    @MainActor @Test func theConnectionRefusesToApproveAReviewItCouldntReadWhole() async throws {
        let json = #"{"id":"t1","title":"r","state":"awaiting_ship","route":"review","waitingOnYou":true,"updatedAt":"x","gate":{"id":"g1","state":"awaiting_ship","requested":{"actions":[{"kind":"pr_review_post","target":"u","payload":{"event":"APPROVE","comments":[{"line":1}]}}]}}}"#
        let machine = FakeMachine()
        let c = MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: { "t" }), isTestHost: true, host: FakeHost().host)
        let decided = await c.github.decide(try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8)), .approved)
        #expect(decided == .failed(GitMachineCard.unreadableLine(ReviewDraft(event: .approve, body: "", comments: [], unreadable: ["line comments"]))))
        #expect(machine.requests.isEmpty)
    }

    @MainActor @Test func aStuckTaskIsRetriedAndStoppedByTheRoutesItsStateTakes() async throws {
        let machine = FakeMachine()
        let host = FakeHost()
        let c = MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: { "t" }), isTestHost: true, host: host.host)
        let stuck = { (state: String) throws -> MachineTask in
            let json = #"{"id":"t1","title":"r","state":"\#(state)","route":"ci_fix","waitingOnYou":true,"updatedAt":"x","reason":"push failed","gate":{"id":"g7","state":"\#(state)","requested":{}}}"#
            return try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8))
        }
        for path in ["decision", "resume", "abort", "archive"] {
            machine.answer("POST /tasks/t1/\(path)", 200, #"{"id":"t1","title":"r","state":"ci_watch","route":"ci_fix","updatedAt":"y"}"#)
        }
        _ = await c.github.retry(try stuck("escalated"))
        #expect(machine.body("POST /tasks/t1/decision") == ["decision": "approved", "gate": "g7"])
        _ = await c.github.stop(try stuck("escalated"))
        #expect(machine.body("POST /tasks/t1/archive") == ["reason": "rejected"])
        _ = await c.github.retry(try stuck("paused_rate_limit"))
        _ = await c.github.stop(try stuck("paused_rate_limit"))
        #expect(machine.requests == ["POST /tasks/t1/decision", "POST /tasks/t1/archive", "POST /tasks/t1/resume", "POST /tasks/t1/abort"])
        #expect(GitMachineCard.title(.init(id: "t1", state: "escalated", action: .fixCI), review: nil, waiting: true) == "Fixing CI stopped")
        #expect(GitMachineCard.title(.init(id: "t1", state: "paused_rate_limit", action: .review), review: nil, waiting: false) == "Reviewing is paused on a usage limit")
    }

    @MainActor @Test func retryingAFailedPostIsNeverOneClick() async throws {
        let machine = FakeMachine()
        let c = MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: { "t" }), isTestHost: true, host: FakeHost().host)
        for state in ["escalated", "paused_rate_limit"] {
            let json = #"{"id":"t1","title":"r","state":"\#(state)","resumeTo":"shipping","route":"review","waitingOnYou":true,"updatedAt":"x","gate":{"id":"g7","state":"\#(state)","requested":{}}}"#
            _ = await c.github.retry(try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8)))
        }
        #expect(machine.requests.isEmpty)
    }

    @MainActor @Test func aConfirmedRetryOfAPostIsSentAndSaysWhatGoes() async throws {
        let machine = FakeMachine()
        let c = MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: { "t" }), isTestHost: true, host: FakeHost().host)
        let json = #"{"id":"t1","title":"r","state":"escalated","resumeTo":"shipping","route":"review","updatedAt":"x","gate":{"id":"g7","state":"escalated","requested":{}}}"#
        let stuck = try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8))
        machine.answer("POST /tasks/t1/decision", 200, #"{"id":"t1","title":"r","state":"shipping","route":"review","updatedAt":"y"}"#)
        // A review not read whole is no confirmation.
        let part = ReviewDraft(event: .comment, body: "b", comments: [], unreadable: ["thread replies"])
        #expect(await c.github.retry(stuck, confirmed: part) == .failed(GitMachineCard.unreadableLine(part)))
        #expect(machine.requests.isEmpty)
        #expect(await c.github.retry(stuck, confirmed: review) == .done)
        #expect(machine.body("POST /tasks/t1/decision") == ["decision": "approved", "gate": "g7"])
        #expect(GitMachineCard.title(.postAgain, task: stuck) == "Post the review again…")
        #expect(GitMachineCard.stillRetries(stuck, stuck) && !GitMachineCard.stillRetries(stuck, nil))
        #expect(GitMachineCard.repostLine(review) == "Retrying posts the review again. " + GitMachineCard.confirmMessage(review)
                + " It may already be on the pull request: look on GitHub first.")
    }

    @Test func aRetriedPostNotReadWholeIsBlockedLikeTheFirstPost() {
        let part = ReviewDraft(event: .comment, body: "b", comments: [], unreadable: ["thread replies"])
        let there = " It may already be on the pull request: look on GitHub first."
        #expect(GitMachineCard.repostLine(part) == GitMachineCard.unreadableLine(part) + there)
        let whole = ReviewDraft(event: .comment, body: "", comments: [], unreadable: ["review"])
        #expect(GitMachineCard.repostLine(whole) == GitMachineCard.unreadableLine(whole) + there)
        #expect(GitMachineCard.repostLine(nil) == "Luna can't read the review you approved, so it won't post it. Post it from the Harness's board." + there)
    }

    private func failedPost(_ escalation: String?, state: String = "escalated") throws -> MachineTask {
        let requested = escalation.map { #"{"escalation":"\#($0)","reason":"the head moved"}"# } ?? #"{"reason":"posting the verdict failed"}"#
        let json = #"{"id":"t1","title":"r","state":"\#(state)","resumeTo":"shipping","route":"review","waitingOnYou":true,"updatedAt":"x","reason":"why","gate":{"id":"g7","state":"\#(state)","requested":\#(requested)}}"#
        return try JSONDecoder().decode(MachineTask.self, from: Data(json.utf8))
    }

    @MainActor @Test func aPostWhoseHeadMovedIsNeverSentAgain() async throws {
        let machine = FakeMachine()
        let c = MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: { "t" }), isTestHost: true, host: FakeHost().host)
        let moved = try failedPost("head_moved")
        #expect(!moved.retryPostsReview)
        _ = await c.github.retry(moved)
        _ = await c.github.retry(moved, confirmed: review)
        #expect(machine.requests.isEmpty)
    }

    @Test func aStuckPostOffersReviewAgainAndAHeadThatMovedNothingThatPosts() throws {
        #expect(GitMachineCard.stuckButtons(try failedPost("head_moved")) == [.stop, .reviewAgain])
        #expect(GitMachineCard.stuckButtons(try failedPost(nil)) == [.stop, .reviewAgain, .postAgain])
        #expect(GitMachineCard.stuckButtons(try failedPost(nil, state: "paused_rate_limit")) == [.stop, .postAgain])
        let other = #"{"id":"t1","title":"r","state":"escalated","resumeTo":"delivering","route":"ci_fix","updatedAt":"x"}"#
        #expect(GitMachineCard.stuckButtons(try JSONDecoder().decode(MachineTask.self, from: Data(other.utf8))) == [.stop, .retry])
        #expect(GitMachineCard.title(.reviewAgain, task: try failedPost("head_moved")) == "Review again")
    }

    @MainActor @Test func reviewAgainSendsTheGateBackAndPostsNothing() async throws {
        let machine = FakeMachine()
        let c = MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: { "t" }), isTestHost: true, host: FakeHost().host)
        machine.answer("POST /tasks/t1/decision", 200, #"{"id":"t1","title":"r","state":"reviewing","route":"review","updatedAt":"y"}"#)
        #expect(await c.github.reviewAgain(try failedPost("head_moved")) == .done)
        #expect(machine.requests == ["POST /tasks/t1/decision"])
        #expect(machine.body("POST /tasks/t1/decision") == ["decision": "sent_back", "gate": "g7"])
    }
}

/// The one card test that lays a view out: it needs a real `NSHostingView`.
@MainActor
@Suite(.serialized, .tags(.ui))
struct GitMachineCardViewTests {
    @Test func theBodyIsNeverCutWhetherOrNotTheRestIsOpened() {
        let height = { (lines: Int, showAll: Bool) -> CGFloat in
            let body = (1...lines).map { "Line \($0)" }.joined(separator: "\n")
            let view = MachineReviewText(review: ReviewDraft(event: .comment, body: body, comments: []), showAll: showAll).frame(width: 360)
            return NSHostingView(rootView: view.lunaEnvironment()).fittingSize.height
        }
        // Every line counts: twelve lines are far taller than four, and opening the rest changes nothing.
        #expect(height(12, false) > height(4, false) + 80)
        #expect(height(12, false) == height(12, true))
    }
}
