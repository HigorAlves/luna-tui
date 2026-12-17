import Testing
import LunaDesign
import Foundation
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The island's tabs: their order, which views light them, and the dot that
/// says something on a tab wants you (docs/design/island/island-redesign.html).
@Suite
struct IslandTabTests {

    @Test func theTabsComeInTheirOrder() {
        #expect(IslandTab.allCases == [.home, .inbox, .today, .sessions, .focus, .chat])
        #expect(IslandTab.allCases.map(\.label) == ["Home", "Inbox", "Today", "Sessions", "Focus", "Chat"])
    }

    @Test func eachTabOpensAViewThatLightsIt() {
        for tab in IslandTab.allCases { #expect(IslandTab.of(tab.view) == tab, "\(tab)") }
    }

    @Test(arguments: [
        (IslandView.overview, IslandTab.home), (.empty, .home), (.integration, .home),
        (.inbox, .inbox), (.plan, .today),
        (.claude, .sessions), (.session, .sessions),
        (.pomodoro, .focus), (.prompt, .chat),
    ])
    func aViewLightsItsTab(_ view: IslandView, _ tab: IslandTab) {
        #expect(IslandTab.of(view) == tab)
    }

    /// Today opens today's plan; Calendar folded into it, GitHub into the Inbox.
    @Test func todayIsThePlanAndInboxItsOwnView() {
        #expect(IslandTab.today.view == .plan)
        #expect(IslandTab.inbox.view == .inbox)
        #expect(!IslandView.allCases.map(\.rawValue).contains("calendar"))
        #expect(!IslandView.allCases.map(\.rawValue).contains("github"))
    }

    /// The moments open on their own and belong to no tab; Drop and Settings
    /// are actions, not places.
    @Test func someViewsLightNoTab() {
        let views: [IslandView] = [.error, .finished, .confused, .greeting, .scene,
                                   .upload, .uploading, .choose, .settings, .mail, .note, .snapping,
                                   .snapFill, .parked, .capture]
        for view in views { #expect(IslandTab.of(view) == nil, "\(view)") }
    }

    // MARK: - Dots

    @Test func inboxWaitsWhenSomethingNeedsYou() {
        #expect(IslandTab.inbox.dot(.init(needsYou: 2)) == .waiting)
        #expect(IslandTab.inbox.dot(.init(needsYou: 0)) == nil)
    }

    @Test func sessionsWaitsOverWorking() {
        #expect(IslandTab.sessions.dot(.init(sessionWaits: true, sessionWorks: true)) == .waiting)
        #expect(IslandTab.sessions.dot(.init(sessionWorks: true)) == .working)
        #expect(IslandTab.sessions.dot(.init()) == nil)
    }

    @Test func todayLightsForAMeetingWithinTenMinutes() {
        #expect(IslandTab.today.dot(.init(minutesToNextEvent: 8)) == .meeting)
        #expect(IslandTab.today.dot(.init(minutesToNextEvent: 0)) == .meeting)
        #expect(IslandTab.today.dot(.init(minutesToNextEvent: 30)) == nil)
        #expect(IslandTab.today.dot(.init()) == nil)
    }

    @Test func theOtherTabsNeverCarryADot() {
        for tab in [IslandTab.home, .focus, .chat] {
            #expect(tab.dot(.init(needsYou: 3, sessionWaits: true, sessionWorks: true, minutesToNextEvent: 1)) == nil, "\(tab)")
        }
    }

    /// Each dot in the colour of what it is: amber waits, blue works, calendar blue.
    @Test func eachDotTakesItsMeaningsColour() {
        #expect(IslandTab.Dot.waiting.hex == BotState.approval.hex)
        #expect(IslandTab.Dot.working.hex == BotState.working.hex)
        #expect(IslandTab.Dot.meeting.hex == IslandTab.Dot.calendarHex)
    }

    /// The current tab's icon is in the buddy's theme.
    @MainActor @Test(.tags(.ui)) func theCurrentTabWearsTheTheme() {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        state.buddySettings.buddy = .miso
        state.buddySettings.resetColors(of: .miso)
        #expect(IslandHeader.accentHex(state) == state.theme.island)
    }
}
