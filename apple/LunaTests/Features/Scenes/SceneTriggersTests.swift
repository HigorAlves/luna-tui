import Testing
import LunaDesign
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// When scenes play, where, and what holds them back — with a stand-in
/// director, guards and clock.
@MainActor
struct SceneTriggersTests {

    /// Records what the triggers asked of the director.
    @MainActor
    final class FakeDirector {
        var playing: SceneStageKind?
        var played: [(id: String, kind: SceneStageKind)] = []
        var idle: [String] = []
        var sentHome = 0, stopped = 0
    }

    private func triggers(_ guards: SceneGuards = SceneGuards(), settings: BuddySettings = BuddySettings(),
                          now: Date = Date()) -> (SceneTriggers, FakeDirector, (SceneGuards) -> Void, (Date) -> Void) {
        let t = SceneTriggers(enabled: true, timers: false), d = FakeDirector()
        var g = guards, clock = now, said: Date?
        t.stage = SceneTriggers.Stage(
            playing: { d.playing },
            play: { s, k, _ in d.played.append((s.id, k)); d.playing = k },
            playIdle: { s in d.idle.append(s.id); d.playing = .island },
            sendHome: { d.sentHome += 1 },
            stopNow: { d.stopped += 1; d.playing = nil })
        t.guards = { g }
        t.settings = { settings }
        t.now = { clock }
        t.calendar = { Self.utc }
        t.buddy = { .miso }
        t.lastMorning = { said }
        t.setLastMorning = { said = $0 }
        return (t, d, { g = $0 }, { clock = $0 })
    }

    /// A fixed calendar and zone: the hour of a morning is the same on every host.
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func at(hour: Int, day: Int = 5) -> Date {
        Self.utc.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: 10))!
    }

    // MARK: Random

    @Test func aRandomScenePlaysOnTheDesktop() {
        let (t, d, _, _) = triggers()
        t.randomDue()
        #expect(d.played.count == 1 && d.played[0].kind == .desktop)
        #expect(SceneLibrary.desktop(for: .miso).map(\.id).contains(d.played[0].id))
        #expect(t.nextRandomAt != nil, "and the next one is scheduled")
    }

    @Test func typingOrAFullScreenAppSendsItIntoTheIsland() {
        for g in [SceneGuards(typing: true), SceneGuards(fullScreen: true)] {
            let (t, d, _, _) = triggers(g)
            t.randomDue()
            #expect(d.played.first?.kind == .island)
        }
    }

    @Test func focusAnApprovalOrSharingHoldsItBack() {
        for g in [SceneGuards(focus: true), SceneGuards(approval: true), SceneGuards(sharing: true)] {
            let (t, d, _, _) = triggers(g)
            t.randomDue()
            #expect(d.played.isEmpty)
        }
    }

    @Test func offMeansNoRandomScenes() {
        var s = BuddySettings(); s.sceneFrequency = .off
        let (t, d, _, _) = triggers(settings: s)
        t.schedule()
        #expect(t.nextRandomAt == nil)
        t.randomDue()
        #expect(d.played.isEmpty)
    }

    @Test func theScheduleFollowsTheFrequency() {
        let now = Date()
        let (t, _, _, _) = triggers(now: now)
        t.schedule()
        let wait = try! #require(t.nextRandomAt).timeIntervalSince(now)
        #expect(wait >= 20 * 60 && wait <= 40 * 60)
    }

    // MARK: Events

    @Test func anEventWaitsForAnApprovalThenPlays() {
        let (t, d, setGuards, _) = triggers(SceneGuards(approval: true))
        #expect(t.event(SceneEventKind.github.sample))
        #expect(d.played.isEmpty && t.queue.count == 1)
        t.check()
        #expect(d.played.isEmpty, "still held")
        setGuards(SceneGuards())
        t.check()
        #expect(d.played.map(\.id) == ["event.github"] && t.queue.isEmpty)
    }

    @Test func anEventCutsARandomSceneShortButNotAnotherEvent() {
        let (t, d, _, _) = triggers()
        t.randomDue()
        t.event(SceneEventKind.taskDone.sample)
        #expect(d.stopped == 1 && d.played.last?.id == "event.taskDone")
        t.event(SceneEventKind.github.sample)
        #expect(d.played.count == 2 && t.queue.map(\.event.id) == ["github"])
        d.playing = nil
        t.finished()
        #expect(d.played.last?.id == "event.github")
    }

    @Test func eventScenesOffLeavesItToTheIsland() {
        var s = BuddySettings(); s.eventScenes = false
        let (t, d, _, _) = triggers(settings: s)
        #expect(!t.event(SceneEventKind.morning.sample))
        #expect(d.played.isEmpty)
    }

    // MARK: While playing

    @Test func screenSharingStopsAtOnceAndFocusSendsHome() {
        let (t, d, setGuards, _) = triggers()
        t.randomDue()
        setGuards(SceneGuards(focus: true)); t.check()
        #expect(d.sentHome == 1 && d.stopped == 0)
        setGuards(SceneGuards(sharing: true)); t.check()
        #expect(d.stopped == 1)
    }

    @Test func typingSendsADesktopSceneHomeButLetsAnIslandOnePlay() {
        let (t, d, setGuards, _) = triggers()
        t.randomDue()
        setGuards(SceneGuards(typing: true)); t.check()
        #expect(d.sentHome == 1)
        d.playing = .island
        t.check()
        #expect(d.sentHome == 1)
    }

    @Test func aMessageCutShortByTypingComesBackInTheIsland() {
        let (t, d, setGuards, _) = triggers()
        t.event(SceneEventKind.github.sample)
        #expect(d.played.last?.kind == .desktop)
        setGuards(SceneGuards(typing: true)); t.check(); t.check()
        #expect(d.sentHome >= 1 && t.queue.count == 1, "waits its turn once, not twice")
        d.playing = nil; t.finished()
        #expect(d.played.count == 2 && d.played.last?.id == "event.github" && d.played.last?.kind == .island)
    }

    // MARK: What happens

    @Test func onlyALongTurnIsWorthAScene() {
        let start = Date()
        let (t, d, _, setNow) = triggers(now: start)
        t.turnStarted(session: "s1", prompt: "Refactor the auth flow\nand more")
        setNow(start.addingTimeInterval(90))
        #expect(!t.turnFinished(session: "s1", terminal: nil))
        t.turnStarted(session: "s2", prompt: "Refactor the auth flow\nand more")
        setNow(start.addingTimeInterval(90 + 14 * 60))
        #expect(t.turnFinished(session: "s2", terminal: nil))
        #expect(d.played.last?.id == "event.taskDone")
        #expect(!t.turnFinished(session: "s2", terminal: nil), "once per turn")
    }

    @Test func theMorningHelloIsSaidOnceAMorning() {
        let (t, d, _, setNow) = triggers(now: at(hour: 8))
        t.morning()
        #expect(d.played.map(\.id) == ["event.morning"])
        d.playing = nil; t.finished()
        setNow(at(hour: 10)); t.morning()
        #expect(d.played.count == 1, "not twice the same day")
        setNow(at(hour: 8, day: 6)); t.morning()
        #expect(d.played.count == 2, "the next morning again")
        d.playing = nil
        let (late, lateD, _, _) = triggers(now: at(hour: 15))
        late.morning()
        #expect(lateD.played.isEmpty, "not in the afternoon")
    }

    @Test func theMorningMessageCountsWhatIsWaiting() {
        typealias T = GitInboxTests
        func snapshot(asked: Int, failing: Int) -> GitHubSnapshot {
            let reviews = (0..<asked).map { T.pr(10 + $0, author: "mkato") }
            let mine = (0..<failing).map { T.pr(20 + $0, checks: T.red) }
            return GitHubSnapshot(login: "me", myPullRequests: mine, myPullRequestCount: mine.count,
                                  reviewRequests: reviews, reviewRequestCount: reviews.count)
        }
        let many = SceneTriggers.morningEvent(snapshot(asked: 2, failing: 1)).text
        #expect(many.contains("2 reviews") && many.contains("1 failing check") && many.contains(" are "))
        let one = SceneTriggers.morningEvent(snapshot(asked: 1, failing: 0)).text
        #expect(one.contains("1 review") && !one.contains("failing") && one.contains(" is "))
        let none = SceneTriggers.morningEvent(nil)
        #expect(none.actions == ["Hi!", "Later"])
        #expect(!SceneTriggers.morningEvent(snapshot(asked: 0, failing: 0)).text.contains("waiting."), "nothing counted: the quiet hello")
    }

    // MARK: Island idle life

    @Test func idleLifeStopsWhenTheIslandHasSomethingToShow() {
        let (t, d, _, _) = triggers()
        t.idleDue()
        #expect(d.idle == ["life"])
        t.islandChanged(mode: .expanded, view: .empty)
        #expect(d.stopped == 0)
        t.islandChanged(mode: .expanded, view: .inbox)
        #expect(d.stopped == 1)
    }

    @Test func idleLifeWaitsForFocusToEnd() {
        let (t, d, _, _) = triggers(SceneGuards(focus: true))
        t.idleDue()
        #expect(d.idle.isEmpty)
    }

    // MARK: What a check costs

    /// How many times the window list is read while `body` runs: it is handed the reader to pass on.
    private func windowReads(_ windows: [[String: Any]] = [], _ body: (_ read: () -> [[String: Any]]) -> Void) -> Int {
        var reads = 0
        body { reads += 1; return windows }
        return reads
    }

    @Test func focusOrAnApprovalHoldsWithoutLookingAtTheDesktop() {
        #expect(windowReads { read in _ = SceneTriggers.guards(focus: true, approval: false, playing: false, hasScreen: true, windows: read) } == 0)
        #expect(windowReads { read in _ = SceneTriggers.guards(focus: false, approval: true, playing: false, hasScreen: true, windows: read) } == 0)
        #expect(windowReads { read in _ = SceneTriggers.guards(focus: false, approval: false, playing: false, hasScreen: true, windows: read) } == 1)
        #expect(windowReads { read in _ = SceneTriggers.guards(focus: true, approval: false, playing: true, hasScreen: true, windows: read) } == 1,
                "a scene that is out still has to hear of a share")
    }

    /// Lid closed, nothing plugged in: every measure a scene takes is against
    /// a screen, and with none the first of them indexed out of range.
    @Test func withNoScreenNothingComesOutAndNothingIsRead() {
        var guards = SceneGuards()
        #expect(windowReads { read in guards = SceneTriggers.guards(focus: false, approval: false, playing: false, hasScreen: false, windows: read) } == 0)
        #expect(guards.held == "no screen")
        #expect(SceneTriggers.guards(focus: false, approval: false, playing: false, hasScreen: true).held == nil)
    }

    @Test func oneLookAtTheDesktopTellsBothSharingAndFullScreen() {
        let screen = IslandGeometry.screenRect()
        let bar: [String: Any] = [kCGWindowOwnerName as String: "zoom.us", kCGWindowLayer as String: 3]
        let full: [String: Any] = ["kCGWindowLayer": 0, "kCGWindowOwnerPID": 1, "kCGWindowNumber": 7, "kCGWindowAlpha": 1.0,
                                   "kCGWindowBounds": ["X": Double(screen.minX), "Y": Double(screen.minY),
                                                       "Width": Double(screen.width), "Height": Double(screen.height)]]
        var g = SceneGuards()
        #expect(windowReads([bar, full]) { read in g = SceneTriggers.guards(focus: false, approval: false, playing: false, hasScreen: true, windows: read) } == 1)
        #expect(g.sharing && g.fullScreen)
        #expect(windowReads { read in g = SceneTriggers.guards(focus: false, approval: false, playing: false, hasScreen: true, windows: read) } == 1)
        #expect(!g.sharing && !g.fullScreen)
    }

    @Test func aWaitingEventIsCheckedLessOftenThanASceneThatIsOut() {
        #expect(SceneTriggers.pollInterval(playing: false) > SceneTriggers.pollInterval(playing: true))
    }

    /// A timer with no tolerance wakes the Mac for itself alone. The random
    /// scene's and idle life's may fire a tenth late, a minute at most.
    @Test func aOneShotTimerMayFireALittleLate() {
        #expect(abs(SceneTriggers.tolerance(for: 3) - 0.3) < 1e-9, "idle life, after three seconds")
        #expect(SceneTriggers.tolerance(for: 5 * 60) == 30, "the soonest random scene")
        #expect(SceneTriggers.tolerance(for: 40 * 60) == 60, "the latest: a minute, not four")
    }

    // MARK: Reading the desktop

    @Test func aWindowFillingTheScreenIsFullScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let display = SceneDisplay(id: 1, frame: screen, visible: screen, hasIsland: true)
        let full = SceneWorld(displays: [display], windows: [SceneWindow(id: 1, frame: screen)], pointer: .zero)
        let normal = SceneWorld(displays: [display], windows: [SceneWindow(id: 1, frame: CGRect(x: 100, y: 100, width: 800, height: 600))], pointer: .zero)
        #expect(SceneTriggers.isFullScreen(full, screen: screen))
        #expect(!SceneTriggers.isFullScreen(normal, screen: screen))
    }

    @Test func aMeetingAppsFloatingBarMeansSharing() {
        let bar: [String: Any] = [kCGWindowOwnerName as String: "zoom.us", kCGWindowLayer as String: 3]
        let meeting: [String: Any] = [kCGWindowOwnerName as String: "zoom.us", kCGWindowLayer as String: 0]
        let other: [String: Any] = [kCGWindowOwnerName as String: "Finder", kCGWindowLayer as String: 3]
        #expect(SceneTriggers.isSharing([meeting, bar]))
        #expect(!SceneTriggers.isSharing([meeting, other]))
    }
}
