import Testing
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The scene runtime: a frame clock scripts await, stages, and a buddy
/// that moves around them. Driven by hand, frame by frame.
@MainActor
struct SceneRuntimeTests {

    private let display = SceneDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                       visible: CGRect(x: 0, y: 24, width: 1440, height: 806), hasIsland: true)
    private let right = SceneDisplay(id: 2, frame: CGRect(x: 1440, y: 0, width: 1280, height: 720),
                                     visible: CGRect(x: 1440, y: 24, width: 1280, height: 696), hasIsland: false)

    private func stage(_ windows: [SceneWindow] = [], two: Bool = false) -> DesktopStage {
        DesktopStage(world: SceneWorld(displays: two ? [display, right] : [display], windows: windows, pointer: CGPoint(x: 700, y: 400)),
                     notch: CGRect(x: 620, y: 0, width: 200, height: 32), size: 64)
    }

    /// Runs `seconds` of frames, letting the scripts waiting on the clock run after each.
    private func run(_ clock: SceneClock, _ seconds: Double) async {
        for _ in 0..<Int(seconds * 60) {
            clock.tick(1.0 / 60)
            for _ in 0..<4 { await Task.yield() }
        }
    }

    private func actor(_ id: BuddyID, _ clock: SceneClock) -> SceneActor {
        SceneActor(buddy: id, clock: clock, home: CGPoint(x: 602, y: 16))
    }

    @Test func aScriptWaitsForFrames() async {
        let clock = SceneClock()
        var frames = 0
        let task = Task { @MainActor in for _ in 0..<3 { _ = try await clock.frame(); frames += 1 } }
        await run(clock, 0.1)
        _ = await task.result
        #expect(frames == 3)
    }

    @Test func aCancelledScriptStopsAtItsNextFrame() async {
        let clock = SceneClock()
        var after = false
        let task = Task { @MainActor in _ = try await clock.frame(); after = true }
        task.cancel()
        await run(clock, 0.1)
        #expect(!after)
    }

    @Test func aFloaterGlidesToWhereItWasSent() async {
        let clock = SceneClock(), a = actor(.luna, clock), st = stage()
        a.place(stage: st, at: CGPoint(x: 200, y: 300))
        let task = Task { @MainActor in try await a.go(to: CGPoint(x: 600, y: 300)) }
        await run(clock, 3)
        _ = await task.result
        #expect(abs(a.x - 600) < 0.5 && abs(a.y - 300) < 0.5)
    }

    @Test func aHopperHopsAndLandsWhereItWasSent() async {
        let clock = SceneClock(), a = actor(.miso, clock), st = stage()
        a.place(stage: st, at: CGPoint(x: 200, y: a.stand(on: 830)))
        let task = Task { @MainActor in try await a.go(to: CGPoint(x: 560, y: a.stand(on: 830))) }
        await run(clock, 4)
        _ = await task.result
        #expect(abs(a.x - 560) < 0.5)
        #expect(abs(a.y + a.foot - 830) < 0.5, "standing on the floor")
    }

    @Test func somethingDroppedLandsOnTheWindowBelow() async {
        let clock = SceneClock(), a = actor(.miso, clock)
        let st = stage([SceneWindow(id: 1, frame: CGRect(x: 100, y: 500, width: 600, height: 300))])
        a.place(stage: st, at: CGPoint(x: 300, y: 100))
        let task = Task { @MainActor in try await a.fall() }
        await run(clock, 3)
        _ = await task.result
        #expect(abs(a.y + a.foot - 500) < 0.5)
    }

    /// The stage works out what there is to land on once per world, not
    /// once per question: its answers are still the world's own, and a new
    /// world is not answered from the old one.
    @Test func theStageRemembersItsSurfacesUntilTheWorldChanges() {
        let st = stage([SceneWindow(id: 2, frame: CGRect(x: 300, y: 150, width: 200, height: 300)),
                        SceneWindow(id: 1, frame: CGRect(x: 100, y: 200, width: 500, height: 300))], two: true)
        var differing: [CGPoint] = []
        for x in stride(from: CGFloat(-40), through: 2760, by: 35) {
            for y in stride(from: CGFloat(0), through: 900, by: 50) where st.ground(x: x, from: y) != st.world.ground(x: x, from: y) {
                differing.append(CGPoint(x: x, y: y))
            }
        }
        #expect(differing.isEmpty)
        #expect(st.ground(x: 200, from: 100) == 200, "the back window's top")
        st.world = SceneWorld(displays: [display], windows: [], pointer: .zero)
        #expect(st.ground(x: 200, from: 100) == 830, "the window is gone: the floor")
    }

    /// The world is read twice a second and its pointer is as old as it is:
    /// a stage given a way to ask answers with where the pointer is now.
    @Test func aStageGivenTheLivePointerDoesNotAnswerFromItsWorld() {
        var live = CGPoint(x: 10, y: 20)
        let world = SceneWorld(displays: [display], windows: [], pointer: CGPoint(x: 700, y: 400))
        let st = DesktopStage(world: world, notch: CGRect(x: 620, y: 0, width: 200, height: 32), size: 64, pointer: { live })
        #expect(st.pointer() == CGPoint(x: 10, y: 20))
        live = CGPoint(x: 300, y: 310)
        #expect(st.pointer() == CGPoint(x: 300, y: 310), "with the same world")
        #expect(stage().pointer() == CGPoint(x: 700, y: 400), "a made-up desktop has only its world's")
    }

    @Test func goingOutGrowsFromTheNotchAndComingHomeShrinksBack() async {
        let clock = SceneClock(), a = actor(.luna, clock), st = stage()
        #expect(!a.out && a.size == SceneActor.homeSize)
        let out = Task { @MainActor in try await a.exit(to: st) }
        await run(clock, 1.5)
        _ = await out.result
        #expect(a.out && a.size == 64)
        #expect(abs(a.x - st.notchExit.x) < 0.5)
        let home = Task { @MainActor in try await a.home(from: st) }
        await run(clock, 3)
        _ = await home.result
        #expect(!a.out && a.size == SceneActor.homeSize && a.x == 602)
    }

    /// Displays line up at the top; the lower part of a taller one has no
    /// neighbour, so a crossing happens where both are tall enough.
    @Test func crossingDisplaysHappensWhereBothAreTallEnough() async {
        let clock = SceneClock(), a = actor(.luna, clock), st = stage(two: true)
        a.place(stage: st, at: CGPoint(x: 1300, y: 850))
        var lowest: CGFloat = 0
        let task = Task { @MainActor in try await a.go(to: CGPoint(x: 1600, y: 600)) }
        for _ in 0..<(60 * 5) {
            clock.tick(1.0 / 60)
            for _ in 0..<4 { await Task.yield() }
            if abs(a.x - 1440) < 30 { lowest = max(lowest, a.y) }
        }
        _ = await task.result
        #expect(abs(a.x - 1600) < 0.5)
        #expect(lowest < 720, "crossed above the bottom of the shorter display, got \(lowest)")
    }

    @Test func theIslandStageIsItsOwnLittleWorld() {
        let island = IslandStage(box: CGRect(x: 420, y: 44, width: 600, height: 138), pointer: { CGPoint(x: 5000, y: 5000) })
        #expect(island.ground(x: 700, from: 0) == 182)
        #expect(island.ledge().y == 182)
        let p = island.pointer()
        #expect(island.box.insetBy(dx: -1, dy: -1).contains(p), "a firefly stands in for a pointer outside")
    }
}
