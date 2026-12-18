import Testing
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A prop that does not say where it draws.
@MainActor
private final class UnboundedProp: SceneProp {
    var dead = false
    var bounds: CGRect? { nil }
    func update(_ dt: CGFloat) {}
    func draw(_ ctx: GraphicsContext) {}
}

/// The director: plays one scene at a time, hides the island's buddy
/// while its own is out, and handles it being clicked, carried, tossed or
/// shooed. Driven by hand, frame by frame, on a made-up desktop.
@MainActor
@Suite(.serialized, .tags(.serial))
struct SceneDirectorTests {

    private let display = SceneDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                       visible: CGRect(x: 0, y: 24, width: 1440, height: 806), hasIsland: true)

    private func stage() -> DesktopStage {
        DesktopStage(world: SceneWorld(displays: [display], windows: [], pointer: CGPoint(x: 700, y: 400)),
                     notch: CGRect(x: 620, y: 0, width: 200, height: 32), size: 64)
    }

    /// Runs `seconds` of frames, letting the scripts waiting on the clock run after each.
    private func run(_ d: SceneDirector, _ seconds: Double) async {
        for _ in 0..<Int(seconds * 60) {
            d.step(dt: 1.0 / 60)
            for _ in 0..<4 { await Task.yield() }
        }
    }

    /// Out, a short wait, and home.
    private let outAndBack = SceneDefinition(id: "test", label: "Test") { a, st, _ in
        try await a.exit(to: st)
        try await a.wait(1)
        try await a.home(from: st)
    }

    /// Out, and a long wait: the test ends it.
    private let staysOut = SceneDefinition(id: "long", label: "Long") { a, st, _ in
        try await a.exit(to: st)
        try await a.wait(60)
    }

    private func director() -> SceneDirector {
        let d = SceneDirector.shared
        d.stopNow()
        d.pointerOverride = CGPoint(x: -500, y: -500)
        d.buttonDownOverride = nil
        d.onFinish = nil
        return d
    }

    private func card() -> SceneCard {
        SceneCard(event: SceneEvent(id: "x", label: "X", source: "Claude Code", icon: "check",
                                    accent: "#34D399", text: "Your long task is done.", actions: ["Show me", "Later"], emote: .happy))
    }

    @Test func aSceneHidesTheIslandBuddyUntilItIsHomeAgain() async throws {
        let d = director()
        var ended: String?
        d.onFinish = { ended = $0.id }
        d.play(outAndBack, stage: stage())
        #expect(d.isPlaying && IslandState.shared.buddyIsOut)
        await run(d, 1)
        let a = try #require(d.actor)
        #expect(a.out && a.size == 64)
        await run(d, 5)
        #expect(!d.isPlaying && !IslandState.shared.buddyIsOut)
        #expect(ended == "test")
        #expect(!a.out && a.size == SceneActor.homeSize)
    }

    @Test func stoppingPutsItHomeAtOnce() async throws {
        let d = director()
        d.play(outAndBack, stage: stage())
        await run(d, 1)
        d.stopNow()
        let a = try #require(d.actor)
        #expect(!d.isPlaying && !IslandState.shared.buddyIsOut)
        #expect(!a.out && a.x == a.home.x && a.y == a.home.y)
    }

    @Test func shooedItGoesHome() async throws {
        let d = director()
        let forever = SceneDefinition(id: "long", label: "Long") { a, st, _ in
            try await a.exit(to: st)
            try await a.wait(60)
        }
        d.play(forever, stage: stage())
        await run(d, 1)
        d.shoo()
        await run(d, 4)
        #expect(!d.isPlaying && !IslandState.shared.buddyIsOut)
    }

    @Test func askingAgainToGoHomeDoesNotRestartTheTrip() async throws {
        let d = director()
        let forever = SceneDefinition(id: "long", label: "Long") { a, st, _ in
            try await a.exit(to: st)
            try await a.go(to: CGPoint(x: 200, y: 600))
            try await a.wait(60)
        }
        d.play(forever, stage: stage())
        await run(d, 3)
        d.sendHome()
        for _ in 0..<8 { await run(d, 0.25); d.sendHome() }   // a guard asks twice a second
        #expect(!d.isPlaying, "home within two seconds")
    }

    @Test func tossedItFallsAndTheSceneCarriesOn() async throws {
        let d = director()
        let forever = SceneDefinition(id: "long", label: "Long") { a, st, _ in
            try await a.exit(to: st)
            try await a.wait(60)
        }
        #expect(!d.grab(), "nothing to pick up at home")
        d.play(forever, stage: stage())
        await run(d, 1)
        let a = try #require(d.actor)
        #expect(d.hitsBuddy(CGPoint(x: a.x, y: a.y)))
        #expect(d.grab())
        d.drag(to: CGPoint(x: 300, y: 300), dt: 1.0 / 60)
        #expect(a.x == 300 && a.y == 300)
        d.release()
        await run(d, 3)
        #expect(!a.grabbed && !a.recovering && a.displaced)
        #expect(d.isPlaying)
        d.stopNow()
    }

    @Test func theShooButtonShowsOnlyWithThePointerNear() async throws {
        let d = director()
        let forever = SceneDefinition(id: "long", label: "Long") { a, st, _ in
            try await a.exit(to: st)
            try await a.wait(60)
        }
        d.play(forever, stage: stage())
        await run(d, 1)
        let a = try #require(d.actor)
        #expect(d.shooButton(pointer: CGPoint(x: a.x + 200, y: a.y)) == nil)
        #expect(d.shooButton(pointer: CGPoint(x: a.x + 10, y: a.y)) != nil)
        d.stopNow()
    }

    @Test func aCardCountsDownOnlyWhileThePointerIsOffIt() async throws {
        let d = director()
        let forever = SceneDefinition(id: "long", label: "Long") { a, st, _ in
            try await a.exit(to: st)
            try await a.wait(60)
        }
        d.play(forever, stage: stage())
        await run(d, 1)
        let card = SceneCard(event: SceneEvent(id: "x", label: "X", source: "Claude Code", icon: "check",
                                               accent: "#34D399", text: "Your long task is done.", actions: ["Show me", "Later"], emote: .happy))
        d.card = card
        await run(d, 1)
        let f = try #require(card.frame)
        #expect(card.t > 0.9)
        d.pointerOverride = CGPoint(x: f.midX, y: f.midY)
        let held = card.t
        await run(d, 1)
        #expect(card.hover && card.t == held)
        d.answer("Show me")
        await run(d, 0.5)
        #expect(card.done == "Show me" && card.isClosed)
        d.stopNow()
    }

    @Test func aCardOpensOnTheSideWithRoom() {
        let a = SceneActor(buddy: .luna, clock: SceneClock(), home: .zero)
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        a.place(stage: stage(), at: CGPoint(x: 300, y: 400))
        let left = SceneCard(event: SceneEvent(id: "x", label: "X", source: "S", icon: "sun", accent: "#FFC14D",
                                               text: "Good morning.", actions: ["Hi"], emote: .happy))
        SceneCardView.layout(left, actor: a, bounds: screen)
        #expect(left.side == 1 && left.frame!.minX > a.x)
        a.place(stage: stage(), at: CGPoint(x: 1380, y: 400))
        let right = SceneCard(event: left.event)
        SceneCardView.layout(right, actor: a, bounds: screen)
        #expect(right.side == -1 && right.frame!.maxX < a.x)
    }

    // MARK: What a frame costs

    /// An island scene watches the pointer every frame: it asks the director,
    /// never the window list.
    @Test func anIslandSceneFollowsThePointerWithoutReadingTheWindowList() async {
        let d = director()
        var reads = 0
        let live = SceneWorldReader.windowInfo
        SceneWorldReader.windowInfo = { reads += 1; return [] }
        defer { SceneWorldReader.windowInfo = live }
        let st = IslandGeometry.sceneStage()
        for _ in 0..<100 { _ = st.pointer() }
        d.play(SceneLibrary.event(SceneEventKind.github.sample), stage: st)
        for _ in 0..<100 {
            d.step(dt: 1.0 / 60)
            for _ in 0..<4 { await Task.yield() }
        }
        #expect(reads == 0)
        d.stopNow()
    }

    /// A card's text is measured when the card is made, not every frame.
    @Test func aCardKeepsTheHeightOfItsMessage() async throws {
        let d = director()
        d.play(staysOut, stage: stage())
        await run(d, 1)
        let c = card()
        #expect(c.height == SceneCardView.height(for: c.event.text))
        d.card = c
        for _ in 0..<30 {
            d.step(dt: 1.0 / 60)
            #expect(c.frame?.height == c.height)
        }
        d.stopNow()
    }

    // MARK: Which screens draw

    private let right = SceneDisplay(id: 2, frame: CGRect(x: 1440, y: 0, width: 1280, height: 720),
                                     visible: CGRect(x: 1440, y: 24, width: 1280, height: 696), hasIsland: false)

    private func twoDisplays() -> DesktopStage {
        DesktopStage(world: SceneWorld(displays: [display, right], windows: [], pointer: CGPoint(x: 700, y: 400)),
                     notch: CGRect(x: 620, y: 0, width: 200, height: 32), size: 64)
    }

    /// A desktop scene may cross to any display, and has a panel on each. A
    /// scene inside the island stays on the island's screen: one panel.
    @Test func aDesktopSceneHasEveryDisplayAndAnIslandSceneOnlyItsOwn() {
        let d = director()
        d.play(staysOut, stage: twoDisplays())
        #expect(d.screens == [display.frame, right.frame])
        d.play(staysOut, stage: IslandStage(box: CGRect(x: 444, y: 40, width: 552, height: 142), pointer: { .zero }))
        #expect(d.screens == [IslandGeometry.screenRect()])
        d.stopNow()
        #expect(d.screens.isEmpty && d.touched.isEmpty)
    }

    /// A display the buddy is not on has nothing new to show, and does not
    /// draw; near the edge both do, and the one it leaves draws a moment
    /// more, so the last picture it shows is an empty one.
    @Test func onlyTheScreensTheSceneLandsOnDraw() async throws {
        let d = director()
        d.play(staysOut, stage: twoDisplays())
        #expect(d.touched.isEmpty, "nothing is drawn while the buddy is home")
        await run(d, 1)
        let a = try #require(d.actor)
        #expect(d.touched == [0], "out under the notch, far from the other display")
        a.x = 1340
        d.step(dt: 1.0 / 60)
        #expect(d.touched == [0, 1], "within reach of the edge")
        a.x = 2140; a.y = 400
        d.step(dt: 1.0 / 60)
        #expect(d.touched == [0, 1], "the screen it left is still drawing")
        await run(d, 0.5)
        #expect(d.touched == [1])
        d.stopNow()
        #expect(d.touched.isEmpty)
    }

    /// A prop draws where it is, not where the buddy is; one that reaches
    /// past its display's edge wakes the next.
    @Test func aPropWakesTheScreensItReaches() async throws {
        let d = director()
        d.play(staysOut, stage: twoDisplays())
        await run(d, 1)
        #expect(d.touched == [0])
        let spot = d.add(SunspotProp(x: 2000, y: 600))
        d.step(dt: 1.0 / 60)
        #expect(d.touched == [0, 1], "a sunspot on the other display")
        spot.dead = true
        await run(d, 0.5)
        #expect(d.touched == [0])
        d.add(WindProp(display.visible, duration: 3))
        d.step(dt: 1.0 / 60)
        #expect(d.touched == [0, 1], "wind over this display blows out onto the next")
        d.stopNow()
    }

    /// A screen wrongly left asleep cuts a prop off at its edge: a prop that
    /// cannot say where it draws has every screen draw.
    @Test func aPropThatCannotSayWhereItDrawsWakesEveryScreen() async throws {
        let d = director()
        d.play(staysOut, stage: twoDisplays())
        await run(d, 1)
        #expect(d.touched == [0])
        d.add(UnboundedProp())
        #expect(d.ink() == nil)
        d.step(dt: 1.0 / 60)
        #expect(d.touched == [0, 1])
        d.stopNow()
    }

    /// The card is drawn beside the buddy, with its tail and its shadow.
    @Test func theCardCountsAmongWhatTheSceneDraws() async throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        IslandState.shared.buddySettings.buddy = .luna   // a floater: no dust kicked up on landing
        let d = director()
        d.play(staysOut, stage: twoDisplays())
        await run(d, 1)
        #expect(d.ink()?.count == 1, "the buddy alone")
        let c = card()
        d.card = c
        d.step(dt: 1.0 / 60)
        let f = try #require(c.frame)
        let ink = try #require(d.ink())
        #expect(ink.count == 2 && ink.contains { $0.contains(f.insetBy(dx: -40, dy: -40)) })
        d.stopNow()
    }

    // MARK: The pointer

    /// The desktop is looked at twice a second; the pointer is asked for
    /// every time, so a scene following it does not follow in steps.
    @Test func aDesktopSceneSeesThePointerWhereItIsNow() {
        let d = director()
        let world = SceneWorld(displays: [display], windows: [], pointer: CGPoint(x: 700, y: 400))
        d.pointerOverride = CGPoint(x: 300, y: 310)
        d.play(staysOut, on: .desktop, world: world)
        #expect(d.stage?.pointer() == CGPoint(x: 300, y: 310), "not where it was when the desktop was read")
        d.pointerOverride = CGPoint(x: 640, y: 480)
        #expect(d.stage?.pointer() == CGPoint(x: 640, y: 480), "and it moves with no new look at the desktop")
        d.stopNow()
        #expect(stage().pointer() == CGPoint(x: 700, y: 400), "a made-up desktop keeps the pointer it was given")
    }

    // MARK: Ending

    /// A toss still playing out when the scene is stopped ends with it: its
    /// fall does not wake up inside the next scene.
    @Test func aTossCutShortLeavesNothingForTheNextScene() async throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        IslandState.shared.buddySettings.buddy = .miso   // a hopper: let go, it falls
        let d = director()
        d.play(staysOut, stage: stage())
        await run(d, 2)
        let a = try #require(d.actor)
        #expect(d.grab())
        d.drag(to: CGPoint(x: 300, y: 300), dt: 1.0 / 60)
        d.release()
        await run(d, 0.1)
        #expect(a.recovering, "still falling")
        d.stopNow()
        for _ in 0..<4 { await Task.yield() }
        #expect(d.clock.waiting == 0, "every script unwound when the scene stopped")
        d.play(staysOut, stage: stage())
        d.step(dt: 1.0 / 60)
        for _ in 0..<4 { await Task.yield() }
        #expect(a.vy == 0, "the old fall is over")
        d.stopNow()
    }

    /// A scene played and stopped in one go — an event arriving as a random
    /// scene starts — has not run yet: stopped, it never does. Its first
    /// lines would put the buddy out and leave props for the next scene.
    @Test func aSceneStoppedBeforeItStartsNeverRuns() async throws {
        let d = director()
        var ran = false
        let leavesAProp = SceneDefinition(id: "prop", label: "Prop") { a, st, d in
            ran = true
            d.add(SunspotProp(x: 300, y: 600))
            try await a.exit(to: st)
            try await a.wait(60)
        }
        d.play(leavesAProp, stage: stage())
        d.stopNow()
        for _ in 0..<4 { await Task.yield() }
        let a = try #require(d.actor)
        #expect(!ran, "not a line of it")
        #expect(!a.out && d.props.isEmpty)
    }

    /// The overlay can miss a mouse-up; the scene would wait on a buddy
    /// nobody is holding.
    @Test func aLostMouseUpStillLetsGo() async throws {
        let d = director()
        defer { d.buttonDownOverride = nil }
        d.play(staysOut, stage: stage())
        await run(d, 1)
        let a = try #require(d.actor)
        d.buttonDownOverride = true
        #expect(d.grab())
        d.step(dt: 1.0 / 60)
        #expect(a.grabbed, "carried while the button is down")
        d.buttonDownOverride = false
        d.step(dt: 1.0 / 60)
        #expect(!a.grabbed && a.recovering, "let go, as if released")
        d.stopNow()
    }

    /// Frames stop coming when the screen sleeps: the scene does not stay
    /// out waiting for them.
    @Test func aSceneWithNoFramesComingEnds() async {
        let d = director()
        d.play(staysOut, stage: stage())
        await run(d, 1)
        d.checkFrames(); d.checkFrames()
        d.step(dt: 1.0 / 60)   // a frame: the count starts again
        d.checkFrames(); d.checkFrames()
        #expect(d.isPlaying)
        d.checkFrames()
        #expect(!d.isPlaying && !IslandState.shared.buddyIsOut)
    }

    // MARK: Any frame rate

    /// The director ticks with the display, 60 times a second or 120: a
    /// scene goes to the same places and lasts as long either way.
    @Test(arguments: [BuddyID.luna, .miso])
    func aScenePlaysTheSameAtAnyFrameRate(_ id: BuddyID) async throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        IslandState.shared.buddySettings.buddy = id
        var reached: [CGPoint] = [], lasted: [Double] = []
        for hz in [60.0, 120.0] {
            let d = director()
            let there = SceneDefinition(id: "there", label: "There") { a, st, _ in
                try await a.exit(to: st)
                try await a.go(to: SceneLibrary.reach(a, st, CGPoint(x: 300, y: 600)))
                reached.append(CGPoint(x: a.x, y: a.y))
                try await a.wait(1)
                try await a.home(from: st)
            }
            d.play(there, stage: stage())
            var t = 0.0
            while d.isPlaying && t < 30 {
                d.step(dt: 1 / hz); t += 1 / hz
                for _ in 0..<4 { await Task.yield() }
            }
            #expect(!d.isPlaying)
            lasted.append(t)
        }
        try #require(reached.count == 2)
        #expect(hypot(reached[0].x - reached[1].x, reached[0].y - reached[1].y) < 0.5)
        #expect(abs(lasted[0] - lasted[1]) < 0.25, "\(lasted)")
    }

    @Test func aCardFollowsAtTheSamePaceAtAnyFrameRate() async throws {
        var behind: [CGFloat] = []
        for hz in [60.0, 120.0] {
            let d = director()
            d.play(staysOut, stage: stage())
            await run(d, 1)
            let a = try #require(d.actor)
            let c = card()
            d.card = c
            d.step(dt: 1 / hz)
            let beside = try #require(c.frame).minX - a.x
            a.x += 300   // moved on: the card eases after it
            for _ in 0..<Int(hz / 10) { d.step(dt: 1 / hz) }
            behind.append(a.x + beside - (try #require(c.frame).minX))
            d.stopNow()
        }
        #expect(behind[0] > 20, "still catching up a tenth of a second later")
        #expect(abs(behind[0] - behind[1]) < 2, "\(behind)")
    }

    /// How many times the window list is read while `body` runs, `windows` standing in for it.
    /// It swaps a static, which is why it lives in this serialized suite.
    private func windowReads(_ windows: [[String: Any]] = [], _ body: () -> Void) -> Int {
        var reads = 0
        let live = SceneWorldReader.windowInfo
        SceneWorldReader.windowInfo = { reads += 1; return windows }
        defer { SceneWorldReader.windowInfo = live }
        body()
        return reads
    }

    /// The guards look at the desktop, and the scene starts on what they saw.
    @Test func startingASceneReadsTheWindowListOnce() {
        let d = SceneDirector.shared
        d.stopNow()
        d.onFinish = nil
        let t = SceneTriggers(enabled: true, timers: false)
        // Typing would send it into the island, and open the real one.
        t.guards = { var g = SceneTriggers.guards(focus: false, approval: false, playing: false, hasScreen: true); g.typing = false; return g }
        let waits = SceneDefinition(id: "waits", label: "Waits") { a, _, _ in _ = try await a.clock.frame() }
        let reads = windowReads {
            #expect(t.tryScene(waits) == nil)
        }
        #expect(d.isPlaying && d.stage?.kind == .desktop)
        #expect(reads == 1)
        d.stopNow()
    }
}
