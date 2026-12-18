import Testing
import LunaDesign
import CoreGraphics
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Every scene, for every buddy, plays to the end and brings the
/// buddy home, on a made-up desktop with two displays and two windows,
/// and inside the island.
@MainActor
@Suite(.serialized, .tags(.heavy))
struct SceneLibraryTests {

    private static let main = SceneDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                           visible: CGRect(x: 0, y: 24, width: 1440, height: 806), hasIsland: true)
    private static let side = SceneDisplay(id: 2, frame: CGRect(x: 1440, y: 0, width: 1280, height: 720),
                                           visible: CGRect(x: 1440, y: 24, width: 1280, height: 696), hasIsland: false)

    private func desktop() -> DesktopStage {
        DesktopStage(world: SceneWorld(displays: [Self.main, Self.side],
                                       windows: [SceneWindow(id: 1, frame: CGRect(x: 160, y: 300, width: 640, height: 420)),
                                                 SceneWindow(id: 2, frame: CGRect(x: 760, y: 200, width: 560, height: 380))],
                                       pointer: CGPoint(x: 700, y: 420)),
                     notch: CGRect(x: 620, y: 0, width: 200, height: 32), size: 64)
    }

    private func island() -> IslandStage {
        IslandStage(box: CGRect(x: 444, y: 40, width: 552, height: 142), pointer: { CGPoint(x: 5000, y: 5000) })
    }

    private func director(_ id: BuddyID) -> SceneDirector {
        let d = SceneDirector.shared
        d.stopNow()
        d.pointerOverride = CGPoint(x: -500, y: -500)
        d.onFinish = nil
        IslandState.shared.buddySettings.buddy = id
        return d
    }

    /// Plays frames until the scene ends, or `limit` seconds pass. Returns the seconds it took.
    @discardableResult
    private func playOut(_ d: SceneDirector, limit: Double = 60) async -> Double {
        var t = 0.0
        while d.isPlaying && t < limit {
            d.step(dt: 1.0 / 60); t += 1.0 / 60
            for _ in 0..<4 { await Task.yield() }
        }
        return t
    }

    nonisolated static let everyone = BuddyID.allCases

    @Test(arguments: everyone)
    func everyDesktopSceneEndsAtHome(_ id: BuddyID) async throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        let scenes = SceneLibrary.desktop(for: id)
        #expect(scenes.count == 7, "five shared and two of its own")
        for s in scenes {
            let d = director(id)
            d.play(s, stage: desktop())
            let took = await playOut(d)
            #expect(!d.isPlaying, "\(id) · \(s.id) still playing after \(took) s")
            let a = try #require(d.actor)
            #expect(!a.out && a.size == SceneActor.homeSize, "\(id) · \(s.id) is home")
            #expect(d.props.isEmpty && d.held == nil && d.card == nil, "\(id) · \(s.id) left nothing behind")
            #expect(a.engine.memory.flags.isEmpty, "\(id) · \(s.id) left its pose")
            #expect(took >= 3 && took <= 30, "\(id) · \(s.id) is short: \(took) s")
            d.stopNow()
        }
    }

    @Test(arguments: everyone)
    func everyIslandSceneEndsAtHome(_ id: BuddyID) async throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        let scenes = SceneLibrary.island(for: id)
        #expect(scenes.count == 4, "three shared and one of its own")
        let box = island().box
        for s in scenes {
            let d = director(id)
            d.play(SceneLibrary.visit(s), stage: island())
            var outside = false, t = 0.0
            while d.isPlaying && t < 60 {
                d.step(dt: 1.0 / 60); t += 1.0 / 60
                for _ in 0..<4 { await Task.yield() }
                if let a = d.actor, a.out, a.size == 46, !box.insetBy(dx: -a.size, dy: -a.size).contains(CGPoint(x: a.x, y: a.y)) { outside = true }
            }
            #expect(!d.isPlaying, "\(id) · \(s.id) ended")
            #expect(!outside, "\(id) · \(s.id) stayed in the island")
            d.stopNow()
        }
    }

    @Test func idleLifeKeepsGoingUntilStopped() async throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        let d = director(.miso)
        d.play(SceneLibrary.idleLife, stage: island())
        let took = await playOut(d, limit: 30)
        #expect(d.isPlaying && took >= 30)
        d.stopNow()
        #expect(!d.isPlaying && !IslandState.shared.buddyIsOut)
    }

    @Test func anEventBringsItsMessageAndTellsTheAnswer() async throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        let d = director(.luna)
        var answer: String?
        d.play(SceneLibrary.event(SceneEventKind.github.sample) { answer = $0 }, stage: desktop())
        var t = 0.0
        while d.card == nil && t < 20 { d.step(dt: 1.0 / 60); t += 1.0 / 60; for _ in 0..<4 { await Task.yield() } }
        let card = try #require(d.card)
        #expect(card.event.count == 3 && card.event.actions == ["Review", "Later"])
        d.answer("Review")
        await playOut(d)
        #expect(answer == "Review")
        #expect(!d.isPlaying && d.card == nil)
    }

    @Test func anUnansweredMessageTimesOut() async throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        let d = director(.kai)
        var answer: String?
        d.play(SceneLibrary.event(SceneEventKind.focusBreak.sample) { answer = $0 }, stage: desktop())
        await playOut(d)
        #expect(answer == "timeout")
    }

    @Test(arguments: SceneEventKind.allCases)
    func everyEventHasItsSourceAndTwoAnswers(_ kind: SceneEventKind) {
        let ev = kind.sample
        #expect(!ev.source.isEmpty && !ev.text.isEmpty)
        #expect(ev.actions.count == 2)
        #expect(["sun", "check", "pr", "timer"].contains(ev.icon))
    }
}
