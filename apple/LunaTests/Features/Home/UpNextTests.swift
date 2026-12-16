import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Home's Up next: the three most pressing things outside the sessions, each
/// opening where it lives (docs/design/island/island-redesign.html, Home A).
@Suite
struct UpNextTests {

    private let now = Calendar.current.date(bySettingHour: 9, minute: 52, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000))!

    private func event(_ title: String, inMinutes m: Double, allDay: Bool = false) -> CalendarEventItem {
        let start = now.addingTimeInterval(m * 60)
        return CalendarEventItem(id: title, title: title, startDate: start, endDate: start.addingTimeInterval(1800),
                                 isAllDay: allDay, colorHex: "#60A5FA")
    }

    private func pr(_ n: Int, checks: GitHubPullRequest.Checks = .passing) -> GitHubPullRequest {
        GitHubPullRequest(repository: "HigorAlves/luna", number: n, title: "PR \(n)",
                          url: URL(string: "https://github.com/HigorAlves/luna/pull/\(n)")!, author: "me", branch: "b",
                          isDraft: false, updatedAt: now, checks: checks, review: .none, hasConflicts: false)
    }

    /// Review requests by a teammate, opened an hour apart, the first longest ago.
    private func github(reviews: Int = 0, failing: Int = 0) -> GitHubSnapshot {
        let asked = (0..<reviews).map { k in
            var p = GitHubPullRequest(repository: "HigorAlves/luna", number: 40 + k, title: "PR", url: URL(string: "https://github.com/HigorAlves/luna/pull/\(40 + k)")!,
                                      author: "ana", branch: "b", isDraft: false, updatedAt: now, checks: .passing, review: .required, hasConflicts: false)
            p.createdAt = now.addingTimeInterval(-Double(reviews - k) * 3600)
            return p
        }
        return GitHubSnapshot(login: "me", myPullRequests: (0..<failing).map { pr(12 + $0, checks: .failing) }, myPullRequestCount: failing,
                              reviewRequests: asked, reviewRequestCount: reviews)
    }

    private func limit(_ p: Int) -> RateLimitWindow {
        RateLimitWindow(kind: "five_hour", percentUsed: p, resetsAt: Calendar.current.date(bySettingHour: 16, minute: 40, second: 0, of: now))
    }

    private func lines(_ build: (inout UpNext.Inputs) -> Void) -> [UpNextLine] {
        var i = UpNext.Inputs(now: now)
        build(&i)
        return UpNext.lines(i)
    }

    @Test func nothingToSayIsEmpty() {
        #expect(lines { _ in }.isEmpty)
    }

    @Test func atMostThreeLines() {
        let r = lines {
            $0.events = [event("Standup", inMinutes: 8)]
            $0.github = github(reviews: 2, failing: 1)
            $0.fiveHour = limit(64)
            $0.focusTodayMinutes = 85
        }
        #expect(r.count == 3)
    }

    /// The study's busy scenario.
    @Test func aMeetingSoonThenFailingChecksThenReviews() {
        let r = lines {
            $0.events = [event("Standup", inMinutes: 8)]
            $0.github = github(reviews: 2, failing: 1)
            $0.fiveHour = limit(64)
        }
        #expect(r.map(\.kind) == [.event, .failingChecks, .reviews])
        #expect(r[0].text == "Standup" && r[0].detail == "in 8 m")
        #expect(r[1].text == "Checks failing on #12" && r[1].detail == "luna")
        #expect(r[2].text == "Review requested · 2" && r[2].detail == "luna #40, oldest, 2 h")
    }

    @Test func theRankingFollowsTheStudy() {
        #expect(UpNext.score(.meetingSoon) == 95)
        #expect(UpNext.score(.limitReached) == 90)
        #expect(UpNext.score(.focusRunning) == 88)
        #expect(UpNext.score(.failingChecks) == 80)
        #expect(UpNext.score(.meetingWithinHour) == 70)
        #expect(UpNext.score(.reviews) == 60)
        #expect(UpNext.score(.deskOffer) == 50)
        #expect(UpNext.score(.limitHalf) == 40)
        #expect(UpNext.score(.meetingLater) == 30)
        #expect(UpNext.score(.focusToday) == 20)
        #expect(UpNext.score(.integrationNews) == 15)
        #expect(UpNext.score(.limitLow) == 10)
    }

    /// NotchHome: led by its time, "in 12 m" inside the hour, its length later; Join at its end.
    @Test func aMeetingReadsByHowNearItIs() {
        let soon = event("Standup", inMinutes: 52)
        let line = lines { $0.events = [soon] }.first
        #expect(line?.detail == "in 52 m" && line?.lead == TodayAgenda.clock(soon.startDate) && line?.mark == .event(hex: "#60A5FA"))
        #expect(line?.action == .openInCalendar(soon), "no link: Open in Calendar")
        #expect(lines { $0.events = [event("Standup", inMinutes: -5)] }.first?.detail == "now")
        let later = event("Design review", inMinutes: 128)
        #expect(lines { $0.events = [later] }.first?.detail == "30 m")
        var meet = event("Standup", inMinutes: 12)
        meet.joinURL = URL(string: "https://meet.google.com/x")
        #expect(lines { $0.events = [meet] }.first?.action == .join(meet))
    }

    @Test func onlyTodaysNextTimedEventCounts() {
        #expect(lines { $0.events = [event("Holiday", inMinutes: -60, allDay: true)] }.isEmpty)
        #expect(lines { $0.events = [event("Tomorrow", inMinutes: 24 * 60)] }.isEmpty)
        #expect(lines { $0.events = [event("Ended", inMinutes: -45)] }.isEmpty)
        #expect(lines { $0.events = [event("B", inMinutes: 90), event("A", inMinutes: 30)] }.map(\.text) == ["A"])
    }

    @Test func theLimitReadsItsPercentOrItsReset() {
        let reached = lines { $0.fiveHour = limit(100) }.first
        #expect(reached?.text == "Claude 100%")
        #expect(reached?.detail == "resets " + limit(100).resetsAt!.formatted(date: .omitted, time: .shortened))
        let half = lines { $0.fiveHour = limit(64) }.first
        #expect(half?.text == "Claude 64%" && half?.detail == "resets " + limit(64).resetsAt!.formatted(date: .omitted, time: .shortened))
        #expect(half?.lead == "5 h" && half?.mark == .meter(percent: 64) && half?.action == nil, "NotchHome's \"5 h ▬ Claude 62%\"")
    }

    @Test func focusRunningOrFocusedToday() {
        #expect(lines { $0.focusRemaining = "18:42" }.first.map { [$0.text, $0.detail] } == ["Focus", "18:42 left"])
        let block = lines { $0.focusTodayMinutes = 85; $0.focusSessionsToday = 2 }.first
        #expect(block.map { [$0.text, $0.detail, $0.lead] } == ["25 m focus", "2 of 4 today", "focus"])
        #expect(block?.action == .startFocus, "a focus block to start")
        #expect(lines { $0.focusTodayMinutes = 0 }.isEmpty)
        #expect(lines { $0.offersFocus = true }.first?.action == .startFocus, "nothing running: a focus block is offered")
    }

    /// A focus paused (a meeting joined) is offered back, never a new one over it.
    @Test func aPausedFocusIsResumedNotStartedOver() {
        let paused = lines { $0.focusPaused = "12:30"; $0.offersFocus = true; $0.focusTodayMinutes = 40 }
        #expect(paused.first.map { [$0.text, $0.detail] } == ["Focus paused", "12:30 left"])
        #expect(paused.first?.action == .resumeFocus && paused.first?.action?.title == "Resume")
        #expect(!paused.contains { $0.action == .startFocus }, "Start only with no focus in progress")
    }

    @Test func severalFailingPullRequestsAreCounted() {
        #expect(lines { $0.github = github(failing: 2) }.first?.text == "Checks failing on 2 pull requests")
    }

    @Test func integrationsSpeakOnlyWithNews() {
        let news = UpNext.News(integration: .vercel, text: "Deploying site", detail: "Vercel")
        let r = lines { $0.news = [news] }
        #expect(r.map(\.kind) == [.integration(.vercel)])
        #expect(r.first?.destination == .integration(.vercel))
    }

    @Test func eachLineKnowsWhereItOpens() {
        let r = lines {
            $0.events = [event("Standup", inMinutes: 8)]
            $0.github = github(reviews: 1)
            $0.fiveHour = limit(70)
        }
        #expect(r.map(\.destination) == [.tab(.today), .git(URL(string: "https://github.com/HigorAlves/luna/pull/40")), .tab(.sessions)])
        #expect(lines { $0.focusRemaining = "1:00" }.first?.destination == .tab(.focus))
    }

    /// The Git study's notch: "Review requested · 2", the oldest named, Open goes to Git with it picked.
    @Test func reviewRequestedNamesTheOldestAndOpensGit() {
        let now = Date()
        func ask(_ repo: String, _ n: Int, hoursAgo: Double) -> GitHubPullRequest {
            GitHubPullRequest(repository: "o/\(repo)", number: n, title: "t", url: URL(string: "https://github.com/o/\(repo)/pull/\(n)")!,
                              author: "mkato", branch: "b", isDraft: false, updatedAt: now.addingTimeInterval(-hoursAgo * 3600),
                              checks: .passing, review: .required, hasConflicts: false)
        }
        let old = ask("pandacode", 212, hoursAgo: 72), new = ask("luna-tui", 87, hoursAgo: 5)
        let gh = GitHubSnapshot(login: "me", myPullRequests: [], myPullRequestCount: 0,
                                reviewRequests: [new, old], reviewRequestCount: 2)
        let line = UpNext.lines(UpNext.Inputs(github: gh, now: now)).first { $0.kind == .reviews }
        #expect(line?.text == "Review requested · 2" && line?.detail == "pandacode #212, oldest, 3 d")
        #expect(line?.destination == .git(old.url) && line?.icon == .symbol("eye"))
        let pull = GitPull(pr: new, mine: false, reviewRequested: true, checks: GitChecks.of(new))
        #expect(UpNext.reviewDetail(pull, of: 1, now: now) == "luna-tui #87, 5 h")
    }

    // MARK: - The writing week

    private let week = PatternTally.WeekSummary(top: [PatternTally.RuleCount(rule: "since or for", count: 7)],
                                                fixesTaken: 64, rewrites: 3, secondsTalked: 1320)

    @Test func theWritingWeekIsALineThatOpensTheCoach() {
        let lines = UpNext.lines(UpNext.Inputs(writingRecap: week, now: now))
        #expect(lines.count == 1)
        #expect(lines.first?.text == "Your writing week")
        #expect(lines.first?.detail == "64 fixes · since or for")
        #expect(lines.first?.destination == .coach)
        #expect(lines.first?.kind == .writingRecap)
    }

    @Test func theWritingWeekNeverPushesOutWhatIsPressing() {
        let lines = UpNext.lines(UpNext.Inputs(events: [event("Standup", inMinutes: 5)], github: github(reviews: 2, failing: 1),
                                               focusTodayMinutes: 50, writingRecap: week, now: now))
        #expect(!lines.contains { $0.kind == .writingRecap })
    }

    // MARK: - A desk offered

    private let coding = UUID()

    @Test func displaysThatConnectAgainOfferTheirDesk() throws {
        let offer = DeskOffer.connected(desk: coding, name: "Coding", display: "Studio Display")
        let line = try #require(lines { $0.deskOffer = offer }.first)
        #expect(line.kind == .desk)
        #expect(line.text == "Studio Display connected")
        #expect(line.detail == "Put your Coding desk back?")
        #expect(line.destination == .desk(coding))
    }

    /// A desk called a desk is not called one twice.
    @Test func aDeskNamedADeskIsNotADeskDesk() {
        let offer = DeskOffer.connected(desk: coding, name: "Desk 2", display: "LG UltraFine")
        #expect(lines { $0.deskOffer = offer }.first?.detail == "Put Desk 2 back?")
    }

    /// Below reviews waiting, above the limit at half.
    @Test func aDeskOfferRanksBelowReviews() {
        let offer = DeskOffer.connected(desk: coding, name: "Coding", display: "Studio Display")
        #expect(lines { $0.deskOffer = offer; $0.github = github(reviews: 2); $0.fiveHour = limit(64) }.map(\.kind)
                == [.reviews, .desk, .limit])
        #expect(lines { $0.deskOffer = offer; $0.events = [event("Standup", inMinutes: 30)] }.map(\.kind)
                == [.event, .desk])
    }

    // MARK: - The windows as they were before focus

    @Test func afterFocusUpNextOffersTheWindowsAsTheyWere() throws {
        let line = try #require(lines { $0.deskOffer = .restoreBeforeFocus }.first)
        #expect(line.kind == .desk, "a question, with its Not now")
        // The question first: "as they were" said whole would not fit the card.
        #expect(line.text == "Put your windows back?")
        #expect(line.detail == "As they were before focus")
        #expect(line.destination == .restoreBeforeFocus)
    }

    /// Where a desk's offer ranks: below reviews waiting, above the limit at half.
    @Test func theWindowsBeforeFocusRankAsADeskOfferDoes() {
        #expect(lines { $0.deskOffer = .restoreBeforeFocus; $0.github = github(reviews: 2); $0.fiveHour = limit(64) }.map(\.kind)
                == [.reviews, .desk, .limit])
    }

    /// Nothing running: the most pressing approved ticket, with Start.
    @Test func anApprovedTicketIsOfferedToStart() {
        let id = UUID()
        let line = lines { $0.readyTicket = (id, "LUNA-47", .high) }.first
        #expect(line?.text == "LUNA-47" && line?.detail == "approved, ready to start" && line?.lead == "ready")
        #expect(line?.mark == .priority(.high) && line?.action == .start(id))
    }

    /// A Start pressed in the notch that did not launch says why on its line.
    @Test func aStartThatDidNotLaunchSaysWhy() {
        let id = UUID()
        let refused = lines { $0.readyTicket = (id, "LUNA-47", .high); $0.readyNote = .refused("The budget for this ticket is spent.") }.first
        #expect(refused?.detail == "Didn't start: The budget for this ticket is spent." && refused?.action == .start(id),
                "the reason on the line; Start stays, to try again")
        let queued = lines { $0.readyTicket = (id, "LUNA-47", .high); $0.readyNote = .queued }.first
        #expect(queued?.detail == "waits for a free slot" && queued?.action == nil, "queued: it starts by itself, nothing to press")
    }

    /// "in N m" rounds up, as the rung and Today count: 11 m 59 s out is "in 12 m".
    @Test func aMeetingWithinTheHourRoundsUp() {
        let e = event("Design review", inMinutes: 11 + 59.0 / 60)
        #expect(lines { $0.events = [e] }.first?.detail == "in 12 m")
        let f = event("Design review", inMinutes: 40.5)
        #expect(lines { $0.events = [f] }.first?.detail == "in 41 m")
    }

    /// What this Mac holds for you dates the line, and the line opens the window.
    @Test func aHeldAskDatesTheLineAndOpensTheWindow() {
        let item = Inbox.Item(kind: .waiting, taskId: UUID(), since: now.addingTimeInterval(-52 * 60), ticket: "LUNA-48", text: "waits on you")
        let line = lines { $0.inbox = (1, "Board: fixed stages", "Answer"); $0.inboxItem = item }.first
        #expect(line?.lead == "52 m" && line?.action == .go("Open ↗"))
    }

    /// Yours ready to merge: Open ↗ on Git's Ready to merge; Merge stays the sheet's.
    @Test func aPullRequestReadyToMergeOpensGit() throws {
        var ready = pr(27)
        ready.mergeState = .clean
        let gh = GitHubSnapshot(login: "me", myPullRequests: [ready], myPullRequestCount: 1,
                                reviewRequests: [], reviewRequestCount: 0)
        try #require(gh.readyToMerge.first != nil)
        let line = lines { $0.github = gh }.first
        #expect(line?.text == "PR #27" && line?.detail == "ready to merge" && line?.action == .go("Open ↗"))
        #expect(line?.destination == .gitReady(ready.url))
    }

    /// One session: the plan's limit stays beside the hero, whatever outranks it.
    @Test func theHeroKeepsTheLimitLine() {
        let busy: (inout UpNext.Inputs) -> Void = {
            $0.events = [event("Standup", inMinutes: 8)]
            $0.github = github(reviews: 2, failing: 1)
            $0.fiveHour = limit(30)
        }
        #expect(!lines(busy).contains { $0.kind == .limit })
        #expect(lines { busy(&$0); $0.pinLimit = true }.last?.kind == .limit)
    }
}
