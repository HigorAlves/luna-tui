import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Comments on a session's diff: their place, where a review may go, and the
/// message the session gets.
struct DiffReviewTests {
    private let root = URL(fileURLWithPath: "/w/luna-notch")
    private let unified = Diff.lines(unified: "@@ -454,3 +454,6 @@\n case .stop(let e):\n+    if e.backgroundTasks > 0 {\n+        pause(e)\n+    } else {\n     finish(e)\n }")

    @Test func aSelectionNamesItsNewLinesAndFirstLine() {
        // Lines: 0 hunk, 1 case (454), 2–4 added (455–457), 5 finish (458), 6 } (459).
        let span = DiffReview.span(unified, selected: 2...4)
        #expect(span.lines == 455...457)
        #expect(span.excerpt == "if e.backgroundTasks > 0 {")
        #expect(DiffReview.span(Diff.lines(old: "a", new: "b"), selected: 0...1).lines == nil, "no header, no numbers")
        #expect(DiffReview.span(Diff.lines(old: "a", new: "b"), selected: 0...1).excerpt == "a")
    }

    @Test func aCommentsPlaceIsItsFileAndLines() {
        let one = ReviewComment(path: "/w/luna-notch/apple/HookServer.swift", lines: 88...88, excerpt: "", kind: .question, text: "?")
        let many = ReviewComment(path: "/w/luna-notch/apple/HookServer.swift", lines: 456...458, excerpt: "", kind: .fix, text: "x")
        let bare = ReviewComment(path: "/w/luna-notch/a.swift", lines: nil, excerpt: "", kind: .nit, text: "x")
        #expect(one.place == "HookServer.swift:88" && many.place == "HookServer.swift:456–458" && bare.place == "a.swift")
        #expect(DiffReview.summary([one, many, bare]) == "3 comments · 2 files")
    }

    /// Codex has no subagent to hand a review to; only next turn waits.
    @Test func destinationsDependOnTheAgent() {
        #expect(ReviewDestination.offered(for: .claudeCode) == [.now, .nextTurn, .subagent, .fork])
        #expect(ReviewDestination.offered(for: .codex) == [.now, .nextTurn, .fork])
        #expect(ReviewDestination.allCases.filter { !$0.steers } == [.nextTurn])
    }

    @Test func theMessageSaysWhatEachKindAsksThenEachComment() {
        let comments = [
            ReviewComment(path: "/w/luna-notch/apple/Luna/Services/HookServer.swift", lines: 456...458,
                          excerpt: "if e.backgroundTasks > 0 {", kind: .fix, text: "What clears the pause?  "),
            ReviewComment(path: "/w/luna-notch/plugin/luna/hooks/register.js", lines: 88...88, excerpt: "", kind: .question, text: "Why not within()?"),
        ]
        let text = DiffReview.message(comments, root: root, to: .now)
        #expect(text.hasPrefix("Review of your changes. For each item: Fix = change the code"))
        #expect(text.contains("1. [Fix] apple/Luna/Services/HookServer.swift L456–458\n> if e.backgroundTasks > 0 {\nWhat clears the pause?\n"))
        #expect(text.contains("2. [Question] plugin/luna/hooks/register.js L88\nWhy not within()?\n"))
        #expect(DiffReview.message(comments, root: root, to: .subagent).hasPrefix("Hand this review to a subagent (the Agent tool)"))
        #expect(!DiffReview.message(comments, root: root, to: .fork).contains("subagent"))
    }

    @MainActor @Test func theTrayKeepsEachSessionsCommentsApart() {
        let tray = ReviewTray()
        let a = UUID(), b = UUID()
        let c = ReviewComment(path: "/x", lines: nil, excerpt: "", kind: .nit, text: "n")
        tray.add(c, for: a)
        tray.add(ReviewComment(path: "/y", lines: nil, excerpt: "", kind: .fix, text: "f"), for: b)
        #expect(tray.comments[a]?.count == 1 && tray.comments[b]?.count == 1)
        tray.remove(c.id, for: a)
        #expect(tray.comments[a]?.isEmpty == true)
        tray.clear(b)
        #expect(tray.comments[b] == nil)
    }

    @Test func eachDestinationAndKindHasItsSymbol() {
        #expect(ReviewDestination.allCases.map(\.symbol) == ["arrow.right.to.line", "clock",
                                                             "point.topleft.down.to.point.bottomright.curvepath", "arrow.triangle.branch"])
        #expect(ReviewComment.Kind.allCases.map(\.symbol) == ["hammer", "questionmark.circle", "minus", "doc"])
    }

    @Test func suggestCodeQuotesTheLinesAsTheyReadNow() {
        let lines = [DiffLine(mark: .same, text: "case .stop(let e):"), DiffLine(mark: .removed, text: "    finish(e)"),
                     DiffLine(mark: .added, text: "    pause(e)")]
        #expect(DiffReview.suggestion(lines, selected: 0...2) == "```suggestion\ncase .stop(let e):\n    pause(e)\n```")
        #expect(DiffReview.suggestion(lines, selected: 1...1) == "```suggestion\n\n```", "a removed line alone suggests nothing")
    }

    @Test func notesSitUnderTheLastOfTheirLines() {
        let a = ReviewComment(path: "/x", lines: 412...413, excerpt: "", kind: .nit, text: "n", anchor: .init(edit: "e1", indices: 3...4))
        let b = ReviewComment(path: "/x", lines: nil, excerpt: "", kind: .fix, text: "f")
        let c = ReviewComment(path: "/x", lines: nil, excerpt: "", kind: .fix, text: "g", anchor: .init(edit: "e2", indices: 0...0))
        let notes = DiffReview.notes([a, b, c], edit: "e1")
        #expect(notes.keys.sorted() == [4] && notes[4]?.map(\.text) == ["n"])
        #expect(DiffReview.lines(412...413) == "L412–413" && DiffReview.lines(88...88) == "L88" && DiffReview.lines(nil) == nil)
    }
}

/// A review leaves the tray only once it was sent.
@MainActor
struct ReviewTraySendTests {
    private func comment(_ text: String) -> ReviewComment {
        ReviewComment(path: "/w/a.swift", lines: 1...1, excerpt: "x", kind: .fix, text: text)
    }

    @Test func aReviewThatFailsToSendStaysInTheTray() async {
        let tray = ReviewTray()
        let session = UUID()
        tray.add(comment("one"), for: session)
        await tray.send(for: session) { _ in false }
        #expect(tray.comments[session]?.map(\.text) == ["one"], "nothing lost when the send throws")
        var delivered: [String] = []
        await tray.send(for: session) { review in delivered = review.map(\.text); return true }
        #expect(delivered == ["one"] && tray.comments[session] == nil)
    }
}
