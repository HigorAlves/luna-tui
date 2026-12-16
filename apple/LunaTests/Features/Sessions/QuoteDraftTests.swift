import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Words picked out of a reply go into the composer as a quote, above what you were writing.
struct QuoteDraftTests {
    @Test func aSelectionIsQuotedAtTheTopOfTheDraft() {
        #expect(QuoteDraft.quote("A PostToolUse cancels the card") == "> A PostToolUse cancels the card")
        #expect(QuoteDraft.quote("  one\ntwo\n\nthree  ") == "> one\n> two\n>\n> three")
        #expect(QuoteDraft.adding("A PostToolUse cancels the card", to: "What if it denies?")
                == "> A PostToolUse cancels the card\n\nWhat if it denies?")
        #expect(QuoteDraft.adding("one", to: "") == "> one\n\n")
        #expect(QuoteDraft.adding("   ", to: "kept") == "kept", "nothing picked, nothing changes")
    }

    @Test func aSecondQuoteFollowsTheFirst() {
        let once = QuoteDraft.adding("A PostToolUse cancels the card", to: "What if it denies?")
        #expect(QuoteDraft.adding("a Stop waits", to: once)
                == "> A PostToolUse cancels the card\n\n> a Stop waits\n\nWhat if it denies?")
    }

    @Test func replyNamesThePromptTheReplyAnswered() {
        #expect(QuoteDraft.adding("lets go", to: "Why?", reply: 2) == "Re: #M2\n> lets go\n\nWhy?")
        let thread = [AgentMessage(role: .user, text: "one"), AgentMessage(role: .assistant, text: "First answer."),
                      AgentMessage(role: .user, text: "two"),
                      AgentMessage(role: .assistant, text: "The **held** request\nlets go as soon as it settles.")]
        #expect(QuoteDraft.number(of: "held request lets go", in: thread) == 2, "found across the line break, markup aside")
        #expect(QuoteDraft.number(of: "First answer", in: thread) == 1)
        #expect(QuoteDraft.number(of: "not in any reply", in: thread) == nil)
    }
}
