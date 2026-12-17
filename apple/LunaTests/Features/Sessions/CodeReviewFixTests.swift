import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Fixes from the redesign's code review.
@MainActor
@Suite(.serialized, .tags(.process))
struct CodeReviewFixTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ title: String, startedMinutesAgo m: Double, lengthMinutes: Double) -> CalendarEventItem {
        let start = now.addingTimeInterval(-m * 60)
        return CalendarEventItem(id: title, title: title, startDate: start,
                                 endDate: start.addingTimeInterval(lengthMinutes * 60), isAllDay: false, colorHex: nil)
    }

    // MARK: - Chat

    /// New chat in the middle of a send emptied the conversation the reply
    /// was about to land in: a crash on failure, a corrupt chat on success.
    @Test func newChatWaitsForTheReply() {
        let state = IslandState.shared
        let saved = (state.chatHistory, state.chatWaiting)
        defer { (state.chatHistory, state.chatWaiting) = saved }
        state.chatHistory = [ChatMessage(role: .user, content: "hi")]
        state.chatWaiting = true
        state.newChat()
        #expect(state.chatHistory.count == 1, "refused while a reply is on its way")
        state.chatWaiting = false
        state.newChat()
        #expect(state.chatHistory.isEmpty)
    }

    // MARK: - Vercel

    /// The sound used to key on the deployment id alone, first seen while
    /// building, so the deploy finishing was never heard.
    @Test func aDeployIsHeardWhenItFinishes() {
        #expect(VercelSource.sound(previous: nil, latest: ("d1", "BUILDING")) == nil, "first sight is silent")
        #expect(VercelSource.sound(previous: ("d1", "BUILDING"), latest: ("d1", "READY")) == "finish")
        #expect(VercelSource.sound(previous: ("d1", "BUILDING"), latest: ("d1", "ERROR")) == "error")
        #expect(VercelSource.sound(previous: ("d1", "READY"), latest: ("d1", "READY")) == nil, "once")
        #expect(VercelSource.sound(previous: ("d1", "READY"), latest: ("d2", "READY")) == "finish", "a new deploy, already done")
        #expect(VercelSource.sound(previous: ("d1", "BUILDING"), latest: ("d1", "CANCELED")) == nil, "a cancel is not an error")
    }

    @Test func vercelKeepsItsError() {
        let state = IslandState.shared
        let saved = state.vercelError
        defer { state.vercelError = saved }
        VercelSource.report("Vercel: 403")
        #expect(state.vercelError == "Vercel: 403")
    }

    // MARK: - Approval

    @Test(arguments: ["ls\r\nrm -rf ~/x", "ls\u{2028}rm -rf ~/x", "ls\u{85}rm -rf ~/x"])
    func everyLineBreakCounts(_ command: String) {
        #expect(!ApprovalCommand.fitsOnOneLine(command))
        #expect(ApprovalCommand.firstLine(command) == "ls")
    }

    // MARK: - GitHub

    /// The news cleared when the island closed from any tab, unseen, and
    /// never when the Inbox, where it is said, was left.
    @Test func gitHubNewsClearsWhenTheTabIsLeft() {
        let state = IslandState.shared
        let saved = (state.view, state.githubAnnouncement)
        defer { state.setView(saved.0); state.githubAnnouncement = saved.1 }
        state.setView(.plan)
        state.githubAnnouncement = "checks failed on luna#12"
        state.setView(.overview)
        #expect(state.githubAnnouncement != nil, "never shown: kept")
        state.setView(.inbox)
        state.setView(.overview)
        #expect(state.githubAnnouncement == nil)
    }

    @Test func heldGitHubNewsLightsTheTab() {
        #expect(IslandTab.inbox.dot(.init(githubNews: true)) == .news)
        #expect(IslandTab.inbox.dot(.init(needsYou: 1, githubNews: true)) == .waiting, "what needs you first")
    }

    // MARK: - Sessions

    @Test func theListFitsItsCard() {
        #expect(SessionsTab.visible(count: 5) == (5, 0))
        #expect(SessionsTab.visible(count: 7) == (4, 3))
    }

    /// The island opened with nothing running stayed on its empty view after
    /// a session started.
    @Test func aStartingSessionMovesTheEmptyViewToHome() {
        let state = IslandState.shared
        let saved = (state.mode, state.view)
        defer { state.setMode(saved.0); state.setView(saved.1) }
        state.tasks.removeAll { $0.id.hasPrefix("claude_") }
        state.setMode(.expanded)
        state.setView(.empty)
        HookServer.shared.processEvent(name: "PreToolUse", payload: [
            "hook_event_name": "PreToolUse", "session_id": "review-sync", "cwd": "/tmp/review", "term_program": "ghostty",
            "tool_name": "Read", "tool_input": ["file_path": "/tmp/x"]])
        #expect(state.view == .overview)
    }

    // MARK: - Auto-close

    @Test func offCancelsACollapseAlreadyOnItsWay() async {
        let fsm = IslandStateMachine()
        fsm.applySettings(autoClose: 15, absence: 10)
        fsm.launch(); fsm.mouseLeft(); fsm.click()
        fsm.homeToCompactDelay = 0.05
        fsm.mouseLeft()
        fsm.applySettings(autoClose: 0, absence: 10)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(fsm.state == .home)
    }

    /// The old field let 0 through, meaning "close after a second". It is Off
    /// now, so a stored 0 from before is migrated once.
    @Test func anOldZeroIsNotSilentlyOff() {
        #expect(IslandState.migratedAutoClose(0, offExists: false) == 15)
        #expect(IslandState.migratedAutoClose(-3, offExists: false) == 15)
        #expect(IslandState.migratedAutoClose(60, offExists: false) == 15, "the old default, as before")
        #expect(IslandState.migratedAutoClose(0, offExists: true) == 0, "chosen since Off exists")
        #expect(IslandState.migratedAutoClose(30, offExists: false) == 30)
    }

    // MARK: - Calendar

    /// A long block already running (9 to 5 "Focus time") kept the closed
    /// island on "Now" all day, hiding everything below it.
    @Test func aLongRunningEventIsNotNowAllDay() {
        let block = event("Focus time", startedMinutesAgo: 120, lengthMinutes: 480)
        let r = CompactRung.pick(.init(events: [block], now: now))
        #expect(r == .rest(.nothing))
        let standup = event("Standup", startedMinutesAgo: -8, lengthMinutes: 15)
        #expect(CompactRung.pick(.init(events: [block, standup], now: now)) == .meeting(minutes: 8, colorHex: nil),
                "the meeting starting soon is seen past the block")
        #expect(CompactRung.pick(.init(events: [event("Just begun", startedMinutesAgo: 4, lengthMinutes: 30)], now: now))
                == .meeting(minutes: 0, colorHex: nil))
    }

    @Test func upNextSkipsALongRunningBlockToo() {
        let block = event("Focus time", startedMinutesAgo: 120, lengthMinutes: 480)
        let lunch = event("Lunch", startedMinutesAgo: -45, lengthMinutes: 60)
        let lines = UpNext.lines(.init(events: [block, lunch], now: now))
        #expect(lines.first?.text == "Lunch")
    }

    // MARK: - Limits

    /// A session stopped by the weekly limit showed the 5-hour window's reset.
    @Test func theLimitShowsTheWindowThatIsUsedUp() {
        let weekly = RateLimitWindow(kind: "seven_day", percentUsed: 100, resetsAt: now.addingTimeInterval(3 * 86400))
        let fiveHour = RateLimitWindow(kind: "five_hour", percentUsed: 40, resetsAt: now.addingTimeInterval(3600))
        let session = AgentTask(id: "claude_x", name: "x", color: "#fff", state: .ratelimit, steps: [], source: .claudeCode)
        let r = CompactRung.pick(.init(sessions: [session], fiveHour: fiveHour, usedUp: weekly, now: now))
        #expect(r == .limited(resetsAt: weekly.resetsAt))
    }
}
