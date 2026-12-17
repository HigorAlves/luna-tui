import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The thin rail at the thread's right edge: a dash per prompt where it falls, the ones find
/// matched lit, "N new below" while you read further up, ⌥↑ ⌥↓ between prompts.
struct PromptRailTests {
    private let p1 = AgentMessage(role: .user, text: "Make the hook let go")
    private let a1 = AgentMessage(role: .assistant, text: "Done, the held request goes.")
    private let p2 = AgentMessage(role: .user, text: "Fix the failing test")
    private let t2 = AgentMessage(role: .tool, text: "Run · xcodebuild",
                                  tool: ToolRecord(id: "t", kind: .command, label: "Run · xcodebuild", detail: "xcodebuild test", finished: true))
    private let a2 = AgentMessage(role: .assistant, text: "Green.")
    private var thread: [AgentMessage] { [p1, a1, p2, t2, a2] }

    @Test func eachPromptsDashSitsAtItsPlaceInTheThread() {
        let dashes = PromptRail.dashes(thread)
        #expect(dashes.map(\.id) == [p1.id, p2.id])
        #expect(dashes.map(\.number) == [1, 2])
        #expect(dashes.map(\.fraction) == [0, 0.4], "index over the thread's count")
        let queued = thread + [AgentMessage(role: .user, text: "later", waiting: .queued)]
        #expect(PromptRail.dashes(queued).count == 2, "a message still waiting has no dash")
        #expect(PromptRail.dashes([]).isEmpty)
    }

    @Test func findsMatchesMarkTheirPrompts() {
        let matches = ThreadFind.matches("held", in: thread, scope: .messages)
        #expect(PromptRail.prompts(with: matches, in: thread) == [p1.id], "the reply's match marks its prompt")
        let tool = ThreadFind.matches("xcodebuild", in: thread, scope: .alsoTools)
        #expect(PromptRail.prompts(with: tool, in: thread) == [p2.id])
        #expect(PromptRail.dashes(thread, hits: [p2.id]).map(\.hit) == [false, true])
    }

    @Test func newBelowCountsWhatArrivedSinceYouScrolledUp() {
        #expect(PromptRail.newBelow(thread, after: a1.id) == 2, "a prompt and a reply; tool rows aren't counted")
        #expect(PromptRail.newBelow(thread, after: a2.id) == 0)
        #expect(PromptRail.newBelow(thread, after: nil) == 0, "following the end, nothing is new below")
        #expect(PromptRail.newBelow(thread, after: UUID()) == 0)
    }

    @Test func optionArrowsStepBetweenPrompts() {
        let prompts = [p1.id, p2.id]
        #expect(PromptRail.step(from: p2.id, prompts: prompts, up: true) == p1.id)
        #expect(PromptRail.step(from: p1.id, prompts: prompts, up: false) == p2.id)
        #expect(PromptRail.step(from: p1.id, prompts: prompts, up: true) == nil, "nothing above the first")
        #expect(PromptRail.step(from: p2.id, prompts: prompts, up: false) == nil)
        #expect(PromptRail.step(from: nil, prompts: prompts, up: true) == p2.id, "from the end, up is the last prompt")
        #expect(PromptRail.step(from: nil, prompts: [], up: true) == nil)
    }

    @Test func theHoverSaysTheNumberTimeAndFirstLine() {
        var p = AgentMessage(role: .user, text: "\nFix the failing routing test.\nThen run it.")
        p.sentAt = nil
        #expect(PromptRail.preview(p, number: 2) == .init(label: "#M2", time: nil, line: "Fix the failing routing test."))
    }
}
