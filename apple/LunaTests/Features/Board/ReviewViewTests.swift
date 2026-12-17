import Foundation
import Testing
import LunaMachine
@testable import Luna

/// The review a gate would post, drawn under its code: which lines of the patch a comment sits on, the words
/// around it and what a confirm sheet says of it.
@Suite struct ReviewHunkTests {
    static let patch = """
    diff --git a/a.ts b/a.ts
    --- a/a.ts
    +++ b/a.ts
    @@ -10,6 +10,7 @@ function f() {
     one
     two
    -old three
    +new three
    +new four
     five
     six
    @@ -40,3 +41,3 @@ g
     forty
    -gone
    +here
    """

    @Test func theNewSideIsFoundByItsNewLineNumber() throws {
        let w = try #require(ReviewHunk.window(patch: Self.patch, line: 12, side: "RIGHT", context: 1))
        #expect(w.lines.map(\.text) == ["old three", "new three", "new four"] && w.target == 1)
        #expect(w.lines[w.target].mark == .added)
    }

    @Test func theOldSideIsFoundByItsOldLineNumber() throws {
        let w = try #require(ReviewHunk.window(patch: Self.patch, line: 12, side: "LEFT", context: 1))
        #expect(w.lines.map(\.text) == ["two", "old three", "new three"] && w.target == 1)
        #expect(w.lines[w.target].mark == .removed)
    }

    @Test func aMissingSideIsTheNewOne() throws {
        let w = try #require(ReviewHunk.window(patch: Self.patch, line: 13, side: nil, context: 0))
        #expect(w.lines.map(\.text) == ["new four"])
    }

    @Test func contextStopsAtTheHunksEdges() throws {
        let w = try #require(ReviewHunk.window(patch: Self.patch, line: 10, side: "RIGHT", context: 3))
        #expect(w.target == 0 && w.lines.count == 4)
        let second = try #require(ReviewHunk.window(patch: Self.patch, line: 41, side: "RIGHT", context: 3))
        #expect(second.lines.map(\.text) == ["forty", "gone", "here"])
        #expect(!second.lines.contains { $0.text == "five" })
    }

    @Test func aLineThePatchDoesNotHaveIsNotFound() {
        #expect(ReviewHunk.window(patch: Self.patch, line: 99, side: "RIGHT") == nil)
        #expect(ReviewHunk.window(patch: "", line: 1, side: nil) == nil)
        #expect(ReviewHunk.window(patch: Self.patch, line: 14, side: "LEFT") != nil, "an unchanged line is on both sides")
    }
}

@Suite struct ReviewWordsTests {
    static let review = ReviewDraft(event: .requestChanges, body: "Body text", comments: [
        .init(path: "a.ts", line: 3, body: "[Nit] one"), .init(path: "a.ts", line: 8, body: "two"), .init(path: "b.ts", line: 1, body: "three"),
    ], threadReplies: [.init(threadId: "T", body: "ok", resolve: true)])

    @Test func theVerdictIsAWordAndTheCountsAreALine() {
        #expect(ReviewWords.verdict(.approve) == "Approve" && ReviewWords.verdict(.requestChanges) == "Request changes")
        #expect(ReviewWords.verdict(.comment) == "Comment" && ReviewWords.verdict(.unknown) == "Verdict can't be read")
        #expect(ReviewWords.counts(Self.review) == "3 line comments · 1 thread reply")
        #expect(ReviewWords.counts(.init(event: .comment, body: "", comments: [.init(path: "a", line: 1, body: "x")])) == "1 line comment")
        #expect(ReviewWords.counts(.init(event: .comment, body: "", comments: [])) == "No line comments")
    }

    @Test func findingsAreCountedByFile() {
        #expect(ReviewWords.findings(Self.review) == ["a.ts": 2, "b.ts": 1])
    }

    @Test func aBodyIsCutOnlyWhenItIsLong() {
        #expect(!ReviewWords.isLong("short"))
        #expect(!ReviewWords.isLong("a\nb\nc"))
        #expect(ReviewWords.isLong("a\nb\nc\nd"))
        #expect(ReviewWords.isLong(String(repeating: "word ", count: 80)))
    }

    @Test func aReviewGateSaysPostReview() throws {
        let t = try Self.ticket(route: "review")
        #expect(ReviewWords.approval(t).verb == "Post review…")
        #expect(ReviewWords.approval(t).text.contains("posted"))
        let other = try Self.ticket(route: "feature", payload: #"{"x":1}"#)
        #expect(ReviewWords.approval(other).verb == "Ship…")
        #expect(ReviewWords.approval(other).text == "The pull request is merged, and the ticket is done.")
        #expect(try ReviewWords.approval(Self.ticket(route: "review", state: "awaiting_approval")).verb == "Approve…")
        #expect(ReviewWords.approval(nil).verb == "Approve…")
        #expect(ReviewWords.gateTitle("Ship…", ships: true, ticket: t) == "Post review…")
        #expect(ReviewWords.gateTitle("Ship…", ships: true, ticket: other) == "Ship…")
        #expect(ReviewWords.gateTitle("Send back…", ships: false, ticket: t) == "Send back…")
    }

    @Test func theConfirmShowsTheWholeReviewAndSaysItWasEdited() {
        var edit = ReviewEdit(Self.review)
        let plain = ReviewWords.confirmFacts(edit)
        #expect(plain.first { $0.label == "Body" }?.value == "Body text")
        #expect(plain.contains { $0.label == "a.ts:3" && $0.value == "[Nit] one" })
        #expect(!plain.contains { $0.label == "Edited" })
        edit.setBody("Changed body, in full."); edit.setEvent(.approve); edit.remove(commentAt: 2)
        let facts = ReviewWords.confirmFacts(edit)
        #expect(facts.first { $0.label == "Verdict" }?.value == "Approve")
        #expect(facts.first { $0.label == "Body" }?.value == "Changed body, in full.")
        #expect(!facts.contains { $0.label == "b.ts:1" })
        #expect(facts.first { $0.label == "Edited" }?.value == "By you: the verdict, the body and 1 removed comment")
    }

    static func ticket(route: String, state: String = "awaiting_ship", payload: String = #"{"event":"COMMENT","body":"b"}"#) throws -> MachineTicket {
        let json = #"{"id":"t1","title":"R","state":"\#(state)","column":"ship","route":"\#(route)","waitingOnYou":true,"updatedAt":"x","gate":{"id":"g1","state":"\#(state)","requested":{"actions":[{"kind":"pr_review_post","target":"u","payload":\#(payload)}]}}}"#
        return try JSONDecoder().decode(MachineTicket.self, from: Data(json.utf8))
    }
}

/// The edits of the review on a ticket's page: they survive a gate that is drafted the same, and are
/// dropped, with a note, when the review they were made on has changed.
@MainActor @Suite struct ReviewEditorTests {
    @Test func aDraftStartsUnedited() {
        let editor = ReviewEditor()
        #expect(editor.current(for: ReviewWordsTests.review).isEdited == false)
    }

    @Test func anEditStaysWhileTheSameReviewIsAskedAgain() {
        let editor = ReviewEditor()
        editor.change(ReviewWordsTests.review) { $0.setBody("mine") }
        editor.reconcile(ReviewWordsTests.review)
        let again = editor.current(for: ReviewWordsTests.review)
        #expect(again.review.body == "mine" && editor.note == nil)
    }

    @Test func aReviewThatChangedDropsTheEditAndSaysSo() {
        let editor = ReviewEditor()
        editor.change(ReviewWordsTests.review) { $0.setBody("mine") }
        let new = ReviewDraft(event: .comment, body: "Another review", comments: [])
        editor.reconcile(new)
        let now = editor.current(for: new)
        #expect(!now.isEdited && now.review.body == "Another review")
        #expect(editor.note == "The review changed on the machine, so your changes were dropped.")
        editor.dismissNote()
        #expect(editor.note == nil)
    }

    @Test func aReviewThatCantBeReadIsNeverEdited() {
        let editor = ReviewEditor()
        let unread = ReviewDraft(event: .unknown, body: "", comments: [], unreadable: ["body"])
        editor.change(unread) { $0.setBody("x") }
        #expect(!editor.current(for: unread).isEdited)
    }
}
