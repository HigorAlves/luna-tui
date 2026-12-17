import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The search results' words (Labs: Session tools), as GxSidebar writes them.
@Suite struct SessionSearchViewTests {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    private func hit(_ place: SessionSearch.Place, role: SessionSearch.Role, at: Date, number: Int? = nil) -> SessionSearch.Hit {
        SessionSearch.Hit(entry: "e", title: "Tighten the hook state", folder: "/w/luna-notch", place: place, source: "Claude Code",
                          role: role, messageIndex: 0, anchorIndex: 0, number: number, at: at, score: 1, snippet: "x", marks: [])
    }

    @Test func theHeadline() {
        #expect(SessionSearchView.headline(query: " PostToolUse ", sessions: 9) == "“PostToolUse” in 9 sessions")
        #expect(SessionSearchView.headline(query: "x", sessions: 1) == "“x” in 1 session")
        #expect(SessionSearchView.messagesLine(31) == "· 31 messages")
    }

    @Test func aCardsMetaLine() {
        let now = utc.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 12))!
        let today = utc.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 10, minute: 16))!
        let earlier = utc.date(from: DateComponents(year: 2026, month: 11, day: 12))!
        #expect(SessionSearchView.meta(hit(.open, role: .reply, at: today), now: now, calendar: utc) == "luna-notch · today 10:16 · reply")
        #expect(SessionSearchView.meta(hit(.previous, role: .prompt, at: earlier, number: 3), now: now, calendar: utc)
                == "luna-notch · 12 Nov · your prompt · #M3")
        #expect(SessionSearchView.meta(hit(.outside, role: .reply, at: earlier), now: now, calendar: utc) == "Claude Code · 12 Nov · reply")
    }

    @Test func theTabs() {
        #expect(SessionSearch.Place.allCases.map(SessionSearchView.placeLabel) == ["Open", "Previous", "Claude Code · terminal"])
    }
}
