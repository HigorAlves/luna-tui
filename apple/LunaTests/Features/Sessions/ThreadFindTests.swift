import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// ⌘F in a session: every match in your prompts, its replies and its thinking, top to bottom;
/// "Also tool output" reaches what the tools ran and said.
struct ThreadFindTests {
    private let run = ToolRecord(id: "t1", kind: .command, label: "Run · grep held", detail: "grep held HookServer.swift",
                                 output: "413: held.removeValue", finished: true)

    private var thread: [AgentMessage] {
        [AgentMessage(role: .user, text: "Why is the card HELD?"),
         AgentMessage(role: .thought, text: "The held request needs the tool id."),
         AgentMessage(role: .assistant, text: "Looking."),
         AgentMessage(role: .tool, text: run.label, tool: run),
         AgentMessage(role: .assistant, text: "The held request lets go. Held no more."),
         AgentMessage(role: .marker, text: "Model changed to held")]
    }

    @Test func matchesIgnoreCaseInPromptsRepliesAndThinking() throws {
        let m = thread
        let found = ThreadFind.matches("held", in: m, scope: .messages)
        try #require(found.count == 4)
        #expect(found.map(\.message) == [m[0].id, m[1].id, m[4].id, m[4].id], "top to bottom; markers and tools aren't searched")
        #expect(found[0].offset == 16 && found[0].length == 4, "HELD at its place in the prompt")
        #expect(found[2].ordinal == 0 && found[3].ordinal == 1, "the second match in the same reply is its second")
        #expect(ThreadFind.matches("  ", in: m, scope: .messages).isEmpty)
        #expect(ThreadFind.matches("nothing", in: m, scope: .messages).isEmpty)
    }

    @Test func alsoToolOutputAddsWhatTheToolsRanAndSaid() throws {
        let m = thread
        let found = ThreadFind.matches("held", in: m, scope: .alsoTools)
        try #require(found.count == 6)
        let tool = found.filter { $0.message == m[3].id }
        #expect(tool.map(\.field) == [.toolDetail, .toolOutput])
        #expect(found.firstIndex { $0.message == m[3].id } == 2, "in thread order, between the replies")
    }

    @Test func stepsWrapBothWays() {
        #expect(ThreadFind.step(nil, count: 3, forward: true) == 0)
        #expect(ThreadFind.step(nil, count: 3, forward: false) == 2)
        #expect(ThreadFind.step(2, count: 3, forward: true) == 0)
        #expect(ThreadFind.step(0, count: 3, forward: false) == 2)
        #expect(ThreadFind.step(1, count: 3, forward: true) == 2)
        #expect(ThreadFind.step(0, count: 0, forward: true) == nil)
        #expect(ThreadFind.counter(current: 2, count: 12) == "3 of 12")
        #expect(ThreadFind.counter(current: nil, count: 0) == "No matches")
    }

    @Test func aMatchInFoldedWorkNamesItsTurnToOpen() throws {
        let m = thread
        let found = ThreadFind.matches("o", in: m, scope: .alsoTools)
        let note = try #require(found.first { $0.message == m[2].id })
        #expect(ThreadFind.turnToOpen(note, in: m) == m[0].id, "a note before the answer sits in the folded work")
        let tool = try #require(found.first { $0.message == m[3].id })
        #expect(ThreadFind.turnToOpen(tool, in: m) == m[0].id)
        let answer = try #require(found.first { $0.message == m[4].id })
        #expect(ThreadFind.turnToOpen(answer, in: m) == nil, "the answer is never folded")
        let prompt = try #require(ThreadFind.matches("card", in: m, scope: .messages).first)
        #expect(ThreadFind.turnToOpen(prompt, in: m) == nil)
    }

    @Test func rangesAreFoundInAnyText() {
        let text = "held, Held, HELD"
        #expect(ThreadFind.ranges(of: "held", in: text).count == 3)
        #expect(ThreadFind.ranges(of: "", in: text).isEmpty)
    }
}
