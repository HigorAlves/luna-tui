import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Search every session's words (Labs: Session tools): prompts and replies of
/// open, Previous and outside sessions, on this Mac only.
@Suite @MainActor struct SessionSearchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ title: String, _ lines: [(AgentMessage.Role, String)], ago: TimeInterval = 0) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: title)
        s.messages = lines.enumerated().map { i, l in
            var m = AgentMessage(role: l.0, text: l.1)
            m.sentAt = now.addingTimeInterval(-ago + Double(i))
            return m
        }
        s.lastActivity = now.addingTimeInterval(-ago)
        return s
    }

    private func index(_ entries: [SessionSearch.Entry]) async -> SessionSearch.Index {
        await SessionSearch.build(entries)
    }

    @Test func searchesOpenAndPreviousPromptsAndReplies() async {
        let open = session("Tighten the hook state", [(.user, "why does the card stay"), (.assistant, "A PostToolUse with the same tool id cancels the card."),
                                                       (.tool, "PostToolUse grep")])
        var closed = SavedSession(session("Hook relay retirement", [(.user, "Forward only what processEvent reads: PostToolUse needs tool_use_id")], ago: 86_400))
        closed.closedAt = now
        let idx = await index(SessionSearch.entries(open: [open], previous: [closed]))
        let r = idx.search("posttooluse")
        #expect(r.hits.count == 2, "a tool row is not a prompt or a reply")
        #expect(r.sessions == 2)
        #expect(Set(r.hits.map(\.place)) == [.open, .previous])
        #expect(r.counts.prompts == 1 && r.counts.replies == 1)
    }

    @Test func scoredByMatchesNewestFirstOnTies() async {
        let a = session("a", [(.assistant, "hook hook hook")], ago: 600)
        let b = session("b", [(.assistant, "one hook")], ago: 0)
        let c = session("c", [(.assistant, "another hook")], ago: 300)
        let idx = await index(SessionSearch.entries(open: [a, b, c], previous: []))
        #expect(idx.search("hook").hits.map(\.title) == ["a", "b", "c"])
    }

    @Test func everyWordMustBeThere() async {
        let a = session("a", [(.assistant, "the hook state is tight")])
        let b = session("b", [(.assistant, "the hook is loose")])
        let idx = await index(SessionSearch.entries(open: [a, b], previous: []))
        #expect(idx.search("hook state").hits.map(\.title) == ["a"])
        #expect(idx.search("  ").hits.isEmpty)
    }

    @Test func snippetsAreSixtyCharactersEitherSide() {
        let text = String(repeating: "a", count: 100) + "NEEDLE" + String(repeating: "b", count: 100)
        let s = SessionSearch.snippet(text, query: ["needle"])
        #expect(s.text.hasPrefix("…") && s.text.hasSuffix("…"))
        #expect(s.text.count == 1 + 60 + 6 + 60 + 1)
        let hit = try? #require(s.hits.first)
        #expect(hit.map { String(Array(s.text)[$0]) } == "NEEDLE")
        let short = SessionSearch.snippet("a needle here", query: ["needle"])
        #expect(short.text == "a needle here" && short.hits == [2..<8])
        #expect(SessionSearch.snippet("line one\nline needle", query: ["needle"]).text == "line one line needle", "one line")
    }

    @Test func filters() async {
        let open = session("open", [(.user, "hook please"), (.assistant, "hook done")])
        var closed = SavedSession(session("closed", [(.assistant, "hook old")]))
        closed.closedAt = now
        let outside = SessionSearch.Entry(id: "claude-abc", title: "pandacode", folder: "/w/pandacode", place: .outside,
                                          source: "Claude Code", lastActivity: now,
                                          messages: [.init(role: .reply, text: "a hook fires")])
        let idx = await index(SessionSearch.entries(open: [open], previous: [closed]) + [outside])
        #expect(idx.search("hook").hits.count == 4)
        #expect(idx.search("hook", filter: .init(role: .prompts)).hits.map(\.title) == ["open"])
        #expect(idx.search("hook", filter: .init(role: .replies)).hits.count == 3)
        #expect(idx.search("hook", filter: .init(place: .open)).hits.count == 2)
        #expect(idx.search("hook", filter: .init(place: .previous)).hits.map(\.title) == ["closed"])
        #expect(idx.search("hook", filter: .init(place: .outside)).hits.map(\.title) == ["pandacode"])
        // The tabs count the role across the place picked.
        let r = idx.search("hook", filter: .init(role: .prompts, place: .open))
        #expect(r.counts.all == 2 && r.counts.prompts == 1 && r.counts.replies == 1)
    }

    @Test func aReplyOpensAtItsTurnsPrompt() async {
        let s = session("s", [(.user, "first"), (.assistant, "the hook answer"), (.user, "second hook")])
        let idx = await index(SessionSearch.entries(open: [s], previous: []))
        let hits = idx.search("hook").hits
        let reply = try? #require(hits.first { $0.role == .reply })
        #expect(reply?.anchorIndex == 0 && reply?.messageIndex == 1)
        #expect(reply?.number == 1)
        let prompt = try? #require(hits.first { $0.role == .prompt })
        #expect(prompt?.anchorIndex == 2 && prompt?.number == 2)
    }

    @Test func builtOffTheMainActor() async {
        let idx = await index(SessionSearch.entries(open: [session("s", [(.user, "x")])], previous: []))
        #expect(!idx.builtOnMainThread)
    }

    @Test func rebuiltOnlyWhenTheListChangesNotPerStreamedPiece() {
        var s = session("s", [(.user, "go"), (.assistant, "wor")])
        s.status = .working
        let before = SessionSearch.signature(open: [s], previous: [], outside: 0)
        s.messages[1].text = "working on it"
        #expect(SessionSearch.signature(open: [s], previous: [], outside: 0) == before, "a streamed piece changes nothing")
        s.status = .idle
        #expect(SessionSearch.signature(open: [s], previous: [], outside: 0) != before, "the turn's end does")
        s.messages.append(AgentMessage(role: .user, text: "more"))
        #expect(SessionSearch.signature(open: [s], previous: [], outside: 0) != before)
    }

    @Test func nothingLeavesTheMac() throws {
        let source = try #require(LunaSources.urls(containing: "/SessionSearch.swift").first)
        let code = try String(contentsOf: source, encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        for needle in ["URLSession", "URLRequest", "Process(", "HookServer.shared.send"] {
            #expect(!code.contains { $0.contains(needle) }, "\(needle)")
        }
    }
}
