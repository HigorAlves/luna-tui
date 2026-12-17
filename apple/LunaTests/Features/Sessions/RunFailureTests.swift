import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A turn that failed says why in a card; an overloaded or dropped connection is tried again
/// quietly, five times at most, and only when the turn had done nothing yet.
struct RunFailureTests {
    @Test func theCLIsFailureTextIsClassified() {
        #expect(RunFailure.kind(#"API Error: 529 {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#) == .overloaded)
        #expect(RunFailure.kind("API Error: 429 rate_limit_error: Number of requests has exceeded your rate limit") == .rateLimited)
        #expect(RunFailure.kind("API Error: Connection error.") == .network)
        #expect(RunFailure.kind("stream disconnected before completion: error sending request") == .network)
        #expect(RunFailure.kind("Invalid API key · Please run /login") == .signedOut)
        #expect(RunFailure.kind("unexpected status 401 Unauthorized") == .signedOut)
        #expect(RunFailure.kind("Claude Code is unable to respond to this request, which appears to violate our Usage Policy") == .refused)
        #expect(RunFailure.kind("Claude Code exited before it finished.") == .other)
    }

    @Test func overloadedAndNetworkAreTriedFiveTimesAtGrowingIntervals() {
        #expect(RunFailure.retries(.overloaded) && RunFailure.retries(.network))
        #expect(!RunFailure.retries(.rateLimited) && !RunFailure.retries(.signedOut) && !RunFailure.retries(.refused) && !RunFailure.retries(.other))
        #expect((1...5).compactMap(RunFailure.delay(attempt:)) == [4, 8, 16, 30, 60])
        #expect(RunFailure.delay(attempt: 6) == nil, "five tries, then it waits for you")
        #expect(RunFailure.delay(attempt: 0) == nil)
    }

    @Test func eachKindOffersWhatHelps() {
        #expect(RunFailure.offers(.overloaded, trying: true) == [.tryNow, .stopTrying, .copyDetails])
        #expect(RunFailure.offers(.network, trying: false) == [.tryNow, .copyDetails])
        #expect(RunFailure.offers(.signedOut, trying: false) == [.signIn, .copyDetails])
        #expect(RunFailure.offers(.other, trying: false) == [.copyDetails])
        #expect(RunFailure.offers(.refused, trying: false) == [.copyDetails])
    }

    @Test func theCardSaysWhatHappenedAndWhatComesNext() {
        #expect(RunFailure.title(.overloaded, agent: "Claude Code", vendor: "Anthropic") == "Claude Code couldn't reach Anthropic")
        #expect(RunFailure.title(.network, agent: "Codex", vendor: nil) == "Codex couldn't reach its model")
        #expect(RunFailure.title(.signedOut, agent: "Codex", vendor: "OpenAI") == "Codex isn't signed in")
        #expect(RunFailure.detail(.overloaded, text: "API Error: 529") == "Overloaded (529).")
        #expect(RunFailure.detail(.other, text: "Claude Code exited before it finished.\nmore") == "Claude Code exited before it finished.")
        #expect(RunFailure.countdown(attempt: 2, seconds: 8) == "Trying again in 8 s, attempt 2 of 5")
        #expect(RunFailure.kept == "Your message is kept.")
    }

    @Test func onlyATurnThatDidNothingYetIsTriedAgain() {
        let prompt = AgentMessage(role: .user, text: "Fix the test")
        #expect(RunFailure.canRetry([prompt]))
        #expect(RunFailure.canRetry([prompt, AgentMessage(role: .thought, text: "hmm")]), "thinking isn't output")
        #expect(!RunFailure.canRetry([prompt, AgentMessage(role: .assistant, text: "Looking.")]), "it had started to answer")
        let tool = ToolRecord(id: "t", kind: .command, label: "Run · ls", detail: "ls")
        #expect(!RunFailure.canRetry([prompt, AgentMessage(role: .tool, text: tool.label, tool: tool)]), "never after a tool ran")
        #expect(RunFailure.canRetry([prompt, AgentMessage(role: .user, text: "next", waiting: .queued)]), "a message queued behind it doesn't count")
        #expect(!RunFailure.canRetry([]))
    }
}
