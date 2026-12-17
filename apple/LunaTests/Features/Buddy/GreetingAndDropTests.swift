import Testing
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The greeting draws the buddy the user picked (the moments themselves: MomentTests).
@MainActor
struct GreetingAndDropTests {

    private func render(_ draw: @escaping (GraphicsContext, CGSize) -> Void) -> CGImage? {
        let r = ImageRenderer(content: Canvas { ctx, size in draw(ctx, size) }.frame(width: 640, height: 220))
        r.scale = 1
        return r.cgImage
    }

    /// By 2.6 s every buddy's greeting has it out and saying hello.
    @Test(arguments: BuddyID.allCases) func theGreetingDrawsEveryBuddy(_ id: BuddyID) throws {
        let player = MomentPlayer(buddy: id, moment: GreetMoments.moment(id), settings: BuddySettings())
        let img = try #require(render { ctx, _ in drawGreeting(ctx, player: player, t: 2.6, tc: .infinity) })
        #expect(BuddyRendering.coverage(img) > 0.005, "\(id)")
    }

    @Test func theContentEyeDraws() throws {
        let img = try #require(render { ctx, size in
            var c = ctx
            c.translateBy(x: size.width / 2, y: size.height / 2)
            BuddyKit.eye(c, .content, w: 40, h: 50, open: 1, sd: 1, ink: .black, time: 0, square: false)
        })
        #expect(BuddyRendering.coverage(img) > 0.002)
    }
}
