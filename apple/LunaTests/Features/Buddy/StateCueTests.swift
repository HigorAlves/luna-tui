import Testing
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The state ring and pip, from the study's STATES and ringFill/statePip.
@MainActor
struct StateCueTests {

    @Test func eachStateMovesItsRingItsOwnWay() {
        let expected: [BotState: StateCueRenderer.RingMotion?] = [
            .idle: nil, .working: .spin, .thinking: .orbit, .searching: .sweep, .finished: .solid, .error: .solid,
            .approval: .pulse, .question: .pulse, .ratelimit: .dashed, .sleeping: .dim, .dizzy: .dashSpin,
        ]
        for s in BotState.allCases { #expect(StateCueRenderer.ring(for: s) == expected[s]!, "\(s)") }
    }

    @Test func eachStateHasItsPipSymbol() {
        let expected: [BotState: StateCueRenderer.PipGlyph?] = [
            .idle: nil, .working: .dots, .thinking: .dots, .searching: .search, .finished: .check, .error: .cross,
            .approval: .bang, .question: .question, .ratelimit: .pause, .sleeping: .z, .dizzy: .dizzy,
        ]
        for s in BotState.allCases { #expect(StateCueRenderer.pip(for: s) == expected[s]!, "\(s)") }
    }

    /// The ring is the silhouette grown by gap + width, minus the silhouette
    /// grown by the gap: a band at a constant distance outside it.
    @Test func theRingIsABandAtAConstantGapOutsideTheSilhouette() {
        let r: CGFloat = 50, gap: CGFloat = 5, w: CGFloat = 3
        let band = StateCueRenderer.ringBand(Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)), gap: gap, width: w)
        #expect(!band.contains(.zero), "nothing inside the buddy")
        #expect(!band.contains(CGPoint(x: r + gap * 0.5, y: 0)), "nothing in the gap")
        #expect(band.contains(CGPoint(x: r + gap + w * 0.5, y: 0)), "the band itself")
        #expect(band.contains(CGPoint(x: 0, y: -(r + gap + w * 0.5))))
        #expect(!band.contains(CGPoint(x: r + gap + w * 1.5, y: 0)), "nothing beyond it")
        let b = band.boundingRect
        #expect(abs(b.width - 2 * (r + gap + w)) < 1.5)
    }

    @Test func theRingFollowsAPartOutsideTheBody() {
        // a body with an ear: the ring goes round the ear too
        let body = Path(ellipseIn: CGRect(x: -40, y: -40, width: 80, height: 80))
        let ear = Path(CGRect(x: 25, y: -70, width: 15, height: 40))
        let band = StateCueRenderer.ringBand(body.union(ear), gap: 4, width: 3)
        #expect(band.contains(CGPoint(x: 32, y: -70 - 4 - 1.5)), "above the ear's tip")
        #expect(!band.contains(CGPoint(x: 32, y: -60)), "not across the ear")
    }

    @Test func aBusyStateDrawsARingAndIdleDoesNot() throws {
        let ringed = try #require(BuddyRendering.image(.luna, state: .working, cue: .ring))
        let plain = try #require(BuddyRendering.image(.luna, state: .working, cue: .none))
        #expect(BuddyRendering.coverage(ringed, alpha: 20) > BuddyRendering.coverage(plain, alpha: 20) + 0.01)
        let idleRing = try #require(BuddyRendering.image(.luna, state: .idle, cue: .ring))
        let idlePlain = try #require(BuddyRendering.image(.luna, state: .idle, cue: .none))
        #expect(abs(BuddyRendering.coverage(idleRing, alpha: 20) - BuddyRendering.coverage(idlePlain, alpha: 20)) < 0.002)
    }

    @Test func thePipShowsForAStateThatHasOne() throws {
        let pip = try #require(BuddyRendering.image(.luna, state: .approval, cue: .pip))
        let none = try #require(BuddyRendering.image(.luna, state: .approval, cue: .none))
        #expect(BuddyRendering.coverage(pip) > BuddyRendering.coverage(none) + 0.005)
    }

    /// The ring used to be built as a path — two unions and a subtraction,
    /// 1 to 4 ms a frame for as long as it showed, which is for as long as a
    /// session works. It is painted now: the same band, to within the
    /// anti-aliasing of its edges.
    @Test func thePaintedBandIsTheBandThePathDescribes() throws {
        let disc = Path(ellipseIn: CGRect(x: -20, y: -20, width: 40, height: 40))
        let shapes: [(String, Path)] = [
            ("disc", disc),
            ("eared", disc.union(Path(CGRect(x: 10, y: -34, width: 8, height: 20)))),
            ("two parts", disc.union(Path(ellipseIn: CGRect(x: 24, y: -30, width: 10, height: 10)))),
            ("thin", Path(roundedRect: CGRect(x: -22, y: -3, width: 44, height: 6), cornerRadius: 3)),
        ]
        let conic = GraphicsContext.Shading.conicGradient(
            Gradient(stops: [.init(color: .white.opacity(0.22), location: 0), .init(color: .white, location: 0),
                             .init(color: .white, location: 0.28), .init(color: .white.opacity(0.22), location: 0.28)]),
            center: .zero, angle: .radians(1))
        func render(_ draw: @escaping (GraphicsContext) -> Void) throws -> [UInt8] {
            let view = Canvas { ctx, size in
                var c = ctx
                c.translateBy(x: size.width / 2, y: size.height / 2)
                draw(c)
            }.frame(width: 100, height: 100)
            let renderer = ImageRenderer(content: view.lunaEnvironment())
            renderer.scale = 2
            return BuddyRendering.pixels(try #require(renderer.cgImage)).bytes
        }
        for (name, silhouette) in shapes {
            for (gap, width) in [(CGFloat(1.6), CGFloat(1.3)), (4, 2.2)] {
                for shading in [GraphicsContext.Shading.color(.white), conic] {
                    let path = try render { $0.fill(StateCueRenderer.ringBand(silhouette, gap: gap, width: width), with: shading) }
                    let painted = try render { StateCueRenderer.fillBand($0, around: silhouette, gap: gap, width: width, with: shading) }
                    // The path is the approximation here: its unions flatten
                    // curves, so its edges sit a fraction of a pixel off the
                    // strokes'. An edge pixel may differ; a whole pixel of
                    // band may not appear or go missing.
                    var band = 0, off = 0, total = 0, worst = 0
                    for i in stride(from: 3, to: path.count, by: 4) {
                        let d = abs(Int(path[i]) - Int(painted[i]))
                        if path[i] > 32 { band += 1 }
                        if d > 40 { off += 1 }
                        total += d
                        worst = max(worst, d)
                    }
                    #expect(band > 200, "\(name): the reference draws a band")
                    #expect(worst < 128, "\(name) gap \(gap): a pixel differs by \(worst) of 255")
                    #expect(Double(off) < Double(band) * 0.08, "\(name) gap \(gap): \(off) of \(band) band pixels differ")
                    #expect(Double(total) / Double(path.count / 4) < 0.6, "\(name) gap \(gap): mean alpha difference")
                }
            }
        }
    }

    @Test func everyRingMotionAndPipGlyphDraws() throws {
        for s in BotState.allCases {
            let img = try #require(BuddyRendering.image(.luna, state: s, cue: .ringPip))
            #expect(BuddyRendering.coverage(img) > 0.15, "\(s)")
        }
    }
}
