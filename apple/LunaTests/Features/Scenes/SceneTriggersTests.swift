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
        t.buddy = { .miso }
        t.lastMorning = { said }
        t.setLastMorning = { said = $0 }
        return (t, d, { g = $0 }, { clock = $0 })
    }

    private func at(hour: Int, day: Int = 5) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: 10))!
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
        #expect(SceneTriggers.morningEvent(nil).text == "Good morning! Nothing is waiting on you yet.")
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

    /// How many times the window list is read while `body` runs, `windows` standing in for it.
    private func windowReads(_ windows: [[String: Any]] = [], _ body: () -> Void) -> Int {
        var reads = 0
        let live = SceneWorldReader.windowInfo
        SceneWorldReader.windowInfo = { reads += 1; return windows }
        defer { SceneWorldReader.windowInfo = live }
        body()
        return reads
    }

    @Test func focusOrAnApprovalHoldsWithoutLookingAtTheDesktop() {
        #expect(windowReads { _ = SceneTriggers.guards(focus: true, approval: false, playing: false) } == 0)
        #expect(windowReads { _ = SceneTriggers.guards(focus: false, approval: true, playing: false) } == 0)
        #expect(windowReads { _ = SceneTriggers.guards(focus: false, approval: false, playing: false) } == 1)
        #expect(windowReads { _ = SceneTriggers.guards(focus: true, approval: false, playing: true) } == 1,
                "a scene that is out still has to hear of a share")
    }

    /// Lid closed, nothing plugged in: every measure a scene takes is against
    /// a screen, and with none the first of them indexed out of range.
    @Test func withNoScreenNothingComesOutAndNothingIsRead() {
        var guards = SceneGuards()
        #expect(windowReads { guards = SceneTriggers.guards(focus: false, approval: false, playing: false, hasScreen: false) } == 0)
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
        #expect(windowReads([bar, full]) { g = SceneTriggers.guards(focus: false, approval: false, playing: false) } == 1)
        #expect(g.sharing && g.fullScreen)
        #expect(windowReads { g = SceneTriggers.guards(focus: false, approval: false, playing: false) } == 1)
        #expect(!g.sharing && !g.fullScreen)
    }

    @Test func aWaitingEventIsCheckedLessOftenThanASceneThatIsOut() {
        #expect(SceneTriggers.pollInterval(playing: true) == 0.5)
        #expect(SceneTriggers.pollInterval(playing: false) == 2)
    }

    /// A timer with no tolerance wakes the Mac for itself alone. The random
    /// scene's and idle life's may fire a tenth late, a minute at most.
    @Test func aOneShotTimerMayFireALittleLate() {
        #expect(abs(SceneTriggers.tolerance(for: 3) - 0.3) < 1e-9, "idle life, after three seconds")
        #expect(SceneTriggers.tolerance(for: 5 * 60) == 30, "the soonest random scene")
        #expect(SceneTriggers.tolerance(for: 40 * 60) == 60, "the latest: a minute, not four")
    }

    /// The guards look at the desktop, and the scene starts on what they saw.
    @Test func startingASceneReadsTheWindowListOnce() {
        let d = SceneDirector.shared
        d.stopNow()
        d.onFinish = nil
        let t = SceneTriggers(enabled: true, timers: false)
        // Typing would send it into the island, and open the real one.
        t.guards = { var g = SceneTriggers.guards(focus: false, approval: false, playing: false); g.typing = false; return g }
        let waits = SceneDefinition(id: "waits", label: "Waits") { a, _, _ in _ = try await a.clock.frame() }
        let reads = windowReads {
            #expect(t.tryScene(waits) == nil)
        }
        #expect(d.isPlaying && d.stage?.kind == .desktop)
        #expect(reads == 1)
        d.stopNow()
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
