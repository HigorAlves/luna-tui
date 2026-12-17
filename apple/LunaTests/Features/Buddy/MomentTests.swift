import Testing
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Every buddy's own greeting and file drop: they play through, keep to the
/// island's shared timing, and leave the buddy where the island expects it.
@MainActor
@Suite(.tags(.heavy))
struct MomentTests {

    private func render(_ w: CGFloat, _ h: CGFloat, _ draw: @escaping (GraphicsContext) -> Void) -> CGImage? {
        let r = ImageRenderer(content: Canvas { ctx, _ in draw(ctx) }.frame(width: w, height: h))
        r.scale = 1
        return r.cgImage
    }

    // MARK: Greeting

    @Test(arguments: BuddyID.allCases)
    func everyGreetingPlaysThroughAndShowsTheBuddy(_ id: BuddyID) throws {
        let player = MomentPlayer(buddy: id, moment: GreetMoments.moment(id), settings: BuddySettings())
        for t: CGFloat in stride(from: 0.1, through: GreetMoments.T.end, by: 0.3) {
            let img = try #require(render(640, 150) { ctx in drawGreeting(ctx, player: player, t: t, tc: .infinity) })
            if t >= 2.25 { #expect(BuddyRendering.coverage(img, alpha: 60) > 0.01, "\(id) at \(t) s") }
        }
    }

    @Test(arguments: BuddyID.allCases)
    func everyGreetingSettlesInTheMiddleAndFoldsIntoTheEar(_ id: BuddyID) {
        let m = GreetMoments.moment(id), ear = CGPoint(x: 120, y: 16)
        let (rest, size) = GreetMoments.restPose(id)
        let settled = GreetMoments.pose(m, id, t: 3.6, tc: .infinity, ear: ear)
        #expect(abs(settled.x - rest.x) < 0.5 && abs(settled.y - rest.y) < 0.5 && abs(settled.s - size) < 0.5, "\(id) rests in the middle")
        let folded = GreetMoments.pose(m, id, t: 4.5, tc: GreetMoments.T.end, ear: ear)
        #expect(abs(folded.x - ear.x) < 0.5 && abs(folded.y - ear.y) < 0.5 && folded.s == 20, "\(id) lands in the ear")
        let early = GreetMoments.pose(m, id, t: 1.2, tc: 1.0, ear: ear)
        #expect(early.s < 96, "\(id) folds even when cut short")
    }

    @Test func theRingAndPipComeInAsTheGreetingSettles() {
        let player = MomentPlayer(buddy: .luna, moment: GreetMoments.moment(.luna), settings: BuddySettings())
        player.advance(to: 3.1)
        #expect(player.engine.state == .idle)
        player.advance(to: 3.45)
        #expect(player.engine.state == .working)
    }

    @Test func kaisWigComesOffAndGoesBackOn() {
        let player = MomentPlayer(buddy: .kai, moment: GreetMoments.moment(.kai), settings: BuddySettings())
        player.advance(to: 1.2)
        #expect(player.engine.memory.flags[KaiBuddy.wigOffFlag] != nil)
        player.advance(to: 2.0)
        #expect(player.engine.memory.flags[KaiBuddy.wigOffFlag] == nil)
    }

    /// Memo drops in as a straight wire before it bends into a clip.
    @Test func memoStartsAsAStraightWire() throws {
        let e = BuddyRendering.engine(.memo)
        let clip = try #require(BuddyRendering.image(of: e, size: 160))
        e.memory.flags[MemoBuddy.poseFlag] = "line"; e.memory.flags["poseName"] = "line"; e.memory["poseK"] = 1
        let wire = try #require(BuddyRendering.image(of: e, size: 160))
        // One strand of wire instead of the clip's three; the eyes are the same.
        #expect(BuddyRendering.coverage(wire) < BuddyRendering.coverage(clip) * 0.85, "less wire than the clip")
    }

    // MARK: File drop

    @Test func theDropsTimingStretchesToTheUpload() {
        let T = DropTimes(upload: 1.6)
        #expect(T.prog1 == T.prog0 + 1.6 && T.back == T.prog1 + 0.77 && T.choose == T.prog1 + 1.32)
        #expect(T.progress(T.prog0) == 0 && abs(T.progress(T.prog1) - 1) < 0.001)
        #expect(abs(DropScene.progressStarts - DropScene.drop - (DropScene.glide + Double(T.prog0 - T.drop))) < 1e-9, "the engine and the moment agree on when progress starts")
    }

    @Test(arguments: BuddyID.allCases)
    func everyDropPlaysThroughAndEndsAtTheChoices(_ id: BuddyID) throws {
        for upload: CGFloat in [1.2, 2.4] {
            let T = DropTimes(upload: upload), m = DropMoments.moment(id, T)
            let player = MomentPlayer(buddy: id, moment: m, settings: BuddySettings())
            player.start(at: T.drop)
            for t in stride(from: T.drop, through: T.choose + 0.2, by: 0.2) {
                let img = try #require(render(640, 176) { ctx in
                    player.advance(to: t)
                    let p = DropMoments.pose(m, t: t, T)
                    m.back?(ctx, t); player.draw(ctx, p); m.front?(ctx, t, p)
                })
                #expect(BuddyRendering.coverage(img, alpha: 60) > 0.004, "\(id) at \(t) s of a \(upload) s upload")
            }
            let end = DropMoments.pose(m, t: T.choose + 0.1, T)
            #expect(abs(end.x - DropMoments.choose.x) < 0.5 && abs(end.y - DropMoments.choose.y) < 0.5 && abs(end.s - DropMoments.chooseSize) < 0.5,
                    "\(id) ends where the choices show it")
        }
    }

    @Test func startingAtTheDropSkipsNothingAfterIt() {
        let T = DropTimes(upload: 2.0)
        let player = MomentPlayer(buddy: .luna, moment: DropMoments.moment(.luna, T), settings: BuddySettings())
        player.start(at: T.drop)
        player.advance(to: T.prog1 + 0.1)
        #expect(player.engine.emoteNow?.emote == .shine, "the success cue played")
    }

    /// The real drop canvas, through a drag, a drop, the glide back and the buddy's take.
    @Test func theDropCanvasDrawsTheBuddyThroughADrop() async throws {
        let engine = UploadSequenceEngine.shared, state = IslandState.shared
        defer { engine.deactivate() }
        engine.enterZone(x: 320, y: 70)
        /// Bright pixels around the rest spot: the buddy, over the dark card.
        func buddyAtRest() throws -> Int {
            let r = ImageRenderer(content: UploadCanvasView(state: state).lunaEnvironment())
            r.scale = 1
            let (b, w, _) = BuddyRendering.pixels(try #require(r.cgImage))
            var n = 0
            for y in 74...134 { for x in 110...170 { let i = (y * w + x) * 4; if Int(b[i]) + Int(b[i + 1]) + Int(b[i + 2]) > 240 { n += 1 } } }
            return n
        }
        #expect(try buddyAtRest() > 150, "at rest as the file comes in")
        engine.performDrop(uploadDuration: 1.2)
        for wait in [0.15, 0.5, 0.8] {
            try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            #expect(try buddyAtRest() > 150, "there through the glide and the take")
        }
    }

    @Test func theEngineHoldsTheMomentDuringTheGlide() {
        let e = UploadSequenceEngine()
        e.enterZone(x: 300, y: 80)
        #expect(e.momentTime(1.7) == 1.7)
        e.performDrop(uploadDuration: 2.0)
        #expect(e.momentTime(DropScene.drop + 0.2) == CGFloat(DropScene.drop))
        #expect(abs(e.momentTime(DropScene.drop + DropScene.glide + 0.5) - CGFloat(DropScene.drop + 0.5)) < 1e-9)
        #expect(e.dropBuddy.x > 0 && e.dropCursor == CGPoint(x: 300, y: 80))
    }
}
