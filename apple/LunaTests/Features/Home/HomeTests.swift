import Testing
import LunaDesign
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Home's Now and next (docs/design/island/island-redesign.html, Home A).
@MainActor
@Suite(.serialized)
struct HomeTests {

    private func session(_ name: String, _ state: BotState) -> AgentTask {
        AgentTask(id: "claude_\(name)", name: name, color: "#EC4899", state: state, steps: [], source: .claudeCode)
    }

    @Test func withNoSessionTheBuddySpeaks() {
        #expect(SessionsCard.Layout.of([]) == .quiet)
    }

    @Test func oneSessionKeepsTheTicker() {
        let s = session("luna", .working)
        #expect(SessionsCard.Layout.of([s]) == .hero(s))
    }

    /// The one waiting on you first, then errors, work, finished.
    @Test func severalBecomeRowsWaitingFirst() {
        let three = [session("a", .working), session("b", .finished), session("c", .approval)]
        guard case .rows(let shown, let more) = SessionsCard.Layout.of(three) else { Issue.record("not rows"); return }
        #expect(shown.map(\.name) == ["c", "a", "b"])
        #expect(more == 0)
    }

    /// Three rows fill the card; past that, two rows and how many more.
    @Test func moreThanThreeSayHowManyMore() {
        let five = [session("a", .working), session("b", .finished), session("c", .approval),
                    session("d", .idle), session("e", .error)]
        guard case .rows(let shown, let more) = SessionsCard.Layout.of(five) else { Issue.record("not rows"); return }
        #expect(shown.map(\.name) == ["c", "e"])
        #expect(more == 3)
    }

    @Test func theLastFinishIsRemembered() {
        let state = IslandState.shared
        state.tasks.removeAll { $0.id.hasPrefix("claude_") }
        let p: [String: Any] = ["hook_event_name": "Stop", "session_id": "home-last", "cwd": "/Users/someone/Developer/korus",
                                "term_program": "ghostty"]
        HookServer.shared.processEvent(name: "UserPromptSubmit", payload: p)
        HookServer.shared.processEvent(name: "Stop", payload: p)
        #expect(state.lastFinished?.name == "korus")
        #expect(state.lastFinished.map { abs($0.at.timeIntervalSinceNow) < 5 } == true)
    }

    @Test func theIslandsStateFeedsUpNext() {
        let state = IslandState.shared
        let saved = (state.calendarEvents, state.rateLimits)
        defer { (state.calendarEvents, state.rateLimits) = saved }
        state.rateLimits = [RateLimitWindow(kind: "seven_day", percentUsed: 5, resetsAt: nil),
                            RateLimitWindow(kind: "five_hour", percentUsed: 64, resetsAt: nil)]
        let i = state.upNextInputs(focusRemaining: "18:42", focusTodayMinutes: 85, now: Date())
        #expect(i.fiveHour?.percentUsed == 64)
        #expect(i.focusRemaining == "18:42" && i.focusTodayMinutes == 85)
    }

    /// Join is calendar blue; Approve and Start are yours to say yes to, in the buddy's colour; the rest are quiet.
    @Test func eachActionTakesItsTone() {
        let e = CalendarEventItem(id: "e", title: "Standup", startDate: Date(), endDate: Date(), isAllDay: false, colorHex: nil)
        #expect(UpNextCard.tone(.join(e)) == .calendar)
        #expect(UpNextCard.tone(.start(UUID())) == .theme)
        #expect(UpNextCard.tone(.startFocus) == .quiet && UpNextCard.tone(.go("Open ↗")) == .quiet)
        #expect(UpNextCard.help(.openInCalendar(e)) == "Open in Calendar")
    }

    @Test func theCardsKeepTheBoardsShareOfTheIslandsWidth() {
        #expect(HomeView.leadWidth(islandWidth: 820) == 330)
        #expect(HomeView.leadWidth(islandWidth: 780) == 311)
    }

    /// The offer Up next shows is the desks' own, while it stands.
    @Test func theDesksOfferFeedsUpNext() throws {
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let laptop = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                usable: CGRect(x: 0, y: 25, width: 1512, height: 944), name: "Built-in Retina Display")
        let studio = DeskScreen(frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
                                usable: CGRect(x: 1512, y: 25, width: 2560, height: 1415), name: "Studio Display")
        let screens = Box([laptop, studio])
        let desks = DeskService(context: { store.mainContext }, windows: { [] }, screens: { screens.value },
                                apply: { _, _ in .noWindow })
        let coding = try #require(desks.save(name: "Coding", slot: 1))
        desks.setOfferOnConnect(coding.id, true)
        SnapService.shared.attachDesks(desks)
        defer { SnapService.shared.attachDesks(nil) }
        #expect(IslandState.shared.upNextInputs(focusRemaining: nil, focusTodayMinutes: 0, now: Date()).deskOffer == nil)
        screens.value = [laptop]
        desks.screensChanged()
        screens.value = [laptop, studio]
        desks.screensChanged()
        #expect(IslandState.shared.upNextInputs(focusRemaining: nil, focusTodayMinutes: 0, now: Date()).deskOffer
                == .connected(desk: coding.id, name: "Coding", display: "Studio Display"))
    }
}
