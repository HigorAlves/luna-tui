import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A message's mentions are drawn in the thread as cards, as Claude's app
/// draws what a message carries: the message keeps what it named (ids and
/// tokens, never the text), through the queue and a relaunch.
@MainActor
@Suite(.tags(.ui))
struct SessionMentionsThreadTests {
    private let ticket = SessionMention(token: "LUNA-14", ref: .task(UUID()))
    private let issue = SessionMention(token: "PLAT-412", ref: .jira("PLAT-412"))

    private func make() -> (AgentSessionStore, FakeTransport) {
        let fake = FakeTransport()
        return (AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }), fake)
    }

    @Test func aSentMessageKeepsWhatItMentioned() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("pick up @LUNA-14", to: id, context: "ctx", mentions: [ticket])
        #expect(store.sessions[0].messages.last?.mentions == [ticket])
        #expect(store.sessions[0].messages.last?.text == "pick up @LUNA-14", "the thread shows the words")
    }

    @Test func aQueuedMessageKeepsWhatItMentioned() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("go", to: id)
        try await store.send("and @PLAT-412", to: id, steer: false, mentions: [issue])
        #expect(store.sessions[0].messages.last?.waiting == .queued)
        #expect(store.sessions[0].messages.last?.mentions == [issue])
    }

    @Test func aRelaunchKeepsAMessagesMentions() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        s.messages = [AgentMessage(role: .user, text: "look at @LUNA-14 and @PLAT-412", mentions: [ticket, issue]),
                      AgentMessage(role: .assistant, text: "On it.")]
        let data = try JSONEncoder().encode(SavedSession(s))
        let back = try #require(try JSONDecoder().decode(SavedSession.self, from: data).session)
        #expect(back.messages.first?.mentions == [ticket, issue])
        #expect(back.messages.last?.mentions.isEmpty == true)
    }

    /// The words with each mention's token apart, so the bubble can tint it.
    @Test func theWordsSplitAroundTheTokens() {
        let parts = SessionMentions.segments("pick up @LUNA-14, then @PLAT-412.", mentions: [ticket, issue])
        #expect(parts == [.text("pick up "), .mention(ticket), .text(", then "), .mention(issue), .text(".")])
        #expect(SessionMentions.segments("no tokens here", mentions: [ticket]) == [.text("no tokens here")])
        #expect(SessionMentions.segments("@LUNA-140 is another", mentions: [ticket]) == [.text("@LUNA-140 is another")])
        #expect(SessionMentions.segments("Pick up @LUNA-14: now", mentions: [ticket]) == [.text("Pick up "), .mention(ticket), .text(": now")],
                "a colon that ends a clause ends the token")
        #expect(SessionMentions.segments("@LUNA-14:x", mentions: [ticket]) == [.text("@LUNA-14:x")])
    }

    /// A chip closed in the composer takes its token out of the words.
    @Test func closingAChipTakesItsTokenOut() {
        #expect(SessionMentions.removing("LUNA-14", from: "pick up @LUNA-14 and @LUNA-140") == "pick up and @LUNA-140")
        #expect(SessionMentions.removing("LUNA-14", from: "@LUNA-14") == "")
    }

    /// A card for something Luna no longer holds says what it was.
    @Test func aCardLunaCannotReadSaysSo() {
        #expect(MentionCard.subtitle(token: "PLAT-412", detail: nil, source: .jira) == "Jira issue · not available here",
                "its title is the token already")
        #expect(MentionCard.subtitle(token: "LUNA-14", detail: "Ticket · Build · Luna", source: .task) == "@LUNA-14 · Ticket · Build · Luna")
    }

    /// Two cards show; a third shows too rather than "+1 more"; past that the rest fold.
    @Test func cardsFoldPastTwo() {
        #expect(MentionCards.shown(2, unfolded: false) == (2, 0))
        #expect(MentionCards.shown(3, unfolded: false) == (3, 0))
        #expect(MentionCards.shown(5, unfolded: false) == (2, 3))
        #expect(MentionCards.shown(5, unfolded: true) == (5, 0))
    }

    /// A composer chip names a ticket by its title, a thread by its token.
    @Test func aChipNamesWhatItPicked() {
        let card = MentionCardModel(symbol: "", kicker: "", title: "Hook state hardening")
        #expect(AgentComposer.chipTitle(ticket, card: card) == "Hook state hardening")
        #expect(AgentComposer.chipTitle(SessionMention(token: "slack:incidents", ref: .slack("C1:1")), card: card) == "@slack:incidents")
        #expect(AgentComposer.chipTitle(issue, card: nil) == "@PLAT-412")
    }

    /// A terminal's prompt carries the block after the words; its thread shows the words.
    @Test func aTerminalsPromptShowsOnlyTheWords() {
        let block = SessionMentions.block([MentionEntry(token: "LUNA-14", kind: "board ticket", body: "Ticket LUNA-14")], tokens: 100)
        #expect(SessionMentions.words("pick up @LUNA-14" + block) == "pick up @LUNA-14")
        #expect(SessionMentions.words("plain") == "plain")
    }

    /// A pull request's page from its id, when the poll no longer holds it.
    @Test func aPullRequestsPageComesFromItsId() {
        #expect(SessionMentions.pullURL("HigorAlves/luna#29")?.absoluteString == "https://github.com/HigorAlves/luna/pull/29")
        #expect(SessionMentions.pullURL("nonsense") == nil)
    }
}
