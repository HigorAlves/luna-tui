import Testing
import LunaDesign
import SwiftUI
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// What scenes draw — the props on the stage and what the buddy holds —
/// actually reaches the screen.
@MainActor
@Suite(.tags(.heavy))
struct ScenePropRenderingTests {

    private func render(_ size: CGFloat = 200, _ draw: @escaping (GraphicsContext) -> Void) -> Double {
        let view = Canvas { ctx, _ in draw(ctx) }.frame(width: size, height: size)
        let r = ImageRenderer(content: view.lunaEnvironment())
        r.scale = 1
        guard let img = r.cgImage else { return 0 }
        return BuddyRendering.coverage(img, alpha: 20)
    }

    private func actor() -> SceneActor {
        let a = SceneActor(buddy: .luna, clock: SceneClock(), home: .zero)
        let st = IslandStage(box: CGRect(x: 0, y: 0, width: 200, height: 200), pointer: { .zero })
        a.place(stage: st, at: CGPoint(x: 100, y: 110))
        a.size = 64
        return a
    }

    nonisolated static let heldKinds: [HeldProp.Kind] = [.book, .juggle, .broom, .telescope, .cloth, .candle, .marshmallow, .mug,
                                                          .phone, .wateringCan, .sunglasses, .placard, .envelope, .stopwatch]

    @Test(arguments: heldKinds)
    func everyHeldPropIsDrawn(_ kind: HeldProp.Kind) {
        let a = actor()
        var h = HeldProp(kind: kind, t: 0.4)
        if kind == .placard { h.event = SceneEventKind.github.sample }
        #expect(render { drawHeldProp($0, actor: a, h) } > 0.002, "\(kind)")
    }

    @Test func stagePropsAreDrawn() {
        let a = actor(), st = IslandStage(box: CGRect(x: 0, y: 0, width: 200, height: 200), pointer: { .zero })
        let box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let props: [String: any SceneProp] = [
            "dust": DustProp(at: CGPoint(x: 100, y: 150), dir: 1),
            "twinkles": TwinklesProp(box, count: 16, life: 3),
            "sparkle": SparkleProp(at: CGPoint(x: 100, y: 100)),
            "puff": PuffProp(at: CGPoint(x: 100, y: 100)),
            "pencil": PencilProp(at: CGPoint(x: 100, y: 120), stage: st),
            "yarn": YarnProp(at: CGPoint(x: 100, y: 120), speed: 0, stage: st),
            "cloud": CloudProp(over: a),
            "sunspot": SunspotProp(x: 100, y: 180),
            "miniTerm": MiniTermProp(at: CGPoint(x: 100, y: 100), lines: ["$ make coffee"]),
            "wig": WigProp(at: CGPoint(x: 100, y: 100), size: 64, stage: st),
            "blocks": BlocksProp(at: CGPoint(x: 60, y: 60)),
            "toyMouse": ToyMouseProp(in: box, floor: 180),
            "toaster": ToasterProp(at: CGPoint(x: 100, y: 180)),
            "balloon": BalloonProp(over: a, text: "It looks like you’re writing code.", popAt: 5),
            "paper": PaperSheetProp(x: 100, floor: 190, size: 64),
            "matrix": MatrixRainProp(box),
        ]
        // Most props show at once; twinkles fade in one star at a time.
        let warm: [String: Int] = ["twinkles": 40]
        for (name, p) in props {
            for _ in 0..<(warm[name] ?? 3) { p.update(1.0 / 30) }
            #expect(render { p.draw($0) } > 0, "\(name)")
        }
    }

    @Test(arguments: ["sun", "check", "pr", "timer"])
    func everyMessageIconIsDrawn(_ icon: String) {
        #expect(render(40) { drawSceneIcon($0, icon, 20, 20, 28, .white) } > 0.02)
    }

    // MARK: Where a prop draws

    /// A canvas with room around the stage, so ink that strays shows.
    private static let canvas = CGSize(width: 900, height: 700)
    private static let room = CGRect(x: 150, y: 100, width: 500, height: 400)

    private func image(_ size: CGSize, _ draw: @escaping (GraphicsContext) -> Void) -> CGImage? {
        let r = ImageRenderer(content: Canvas { ctx, _ in draw(ctx) }.frame(width: size.width, height: size.height))
        r.scale = 1
        return r.cgImage
    }

    /// The smallest rectangle holding every pixel inked at all, in the canvas's points.
    private func inkBox(_ img: CGImage) -> CGRect? {
        let (b, w, h) = BuddyRendering.pixels(img)
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        b.withUnsafeBufferPointer { p in
            for y in 0..<h {
                for x in 0..<w where p[(y * w + x) * 4 + 3] > 0 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
            }
        }
        return x1 < 0 ? nil : CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }

    nonisolated static let propNames = ["dust", "twinkles", "shootingStar", "sparkle", "puff", "emberSpark", "scanLine", "pencil", "yarn",
                                        "cloud", "sunspot", "miniTerm", "wind", "wig", "countStars", "blocks", "toyMouse", "matrix",
                                        "toaster", "balloon", "paper", "campfire"]

    /// A prop on the stage, and what the scene does to it at each thirtieth of a second.
    private func staged(_ name: String, actor a: SceneActor, stage st: any SceneStage) -> (prop: any SceneProp, poke: (Int) -> Void)? {
        let r = Self.room
        switch name {
        case "dust": return (DustProp(at: CGPoint(x: 400, y: 500), dir: 1), { _ in })
        case "twinkles": return (TwinklesProp(r.insetBy(dx: 60, dy: 60), count: 16, life: 3), { _ in })
        case "shootingStar": return (ShootingStarProp(from: CGPoint(x: 200, y: 150), to: CGPoint(x: 600, y: 300), duration: 1.1), { _ in })
        case "sparkle": return (SparkleProp(at: CGPoint(x: 400, y: 300)), { _ in })
        case "puff": return (PuffProp(at: CGPoint(x: 400, y: 300)), { _ in })
        case "emberSpark": return (EmberSparkProp(at: CGPoint(x: 400, y: 300)), { _ in })
        case "scanLine": return (ScanLineProp(r.insetBy(dx: 60, dy: 60), duration: 2.6, color: RGB(hex: "#7CC4FF")), { _ in })
        case "pencil":
            let p = PencilProp(at: CGPoint(x: 400, y: 300), stage: st)
            return (p, { if $0 == 3 { p.push(170) } })
        case "yarn": return (YarnProp(at: CGPoint(x: 200, y: 300), speed: 260, stage: st), { _ in })
        case "cloud":
            let p = CloudProp(over: a)
            return (p, { if $0 == 60 { p.leave() } })
        case "sunspot":
            let p = SunspotProp(x: 400, y: 600)
            return (p, { if $0 == 60 { p.fade() } })
        case "miniTerm":
            let p = MiniTermProp(at: CGPoint(x: 400, y: 300), lines: ["$ make coffee", "brewing…", "done ✓"])
            return (p, { if $0 == 100 { p.close() } })
        case "wind": return (WindProp(r, duration: 3.8), { _ in })
        case "wig": return (WigProp(at: CGPoint(x: 300, y: 250), size: 64, stage: st), { _ in })
        case "countStars": return (CountStarsProp(r.insetBy(dx: 40, dy: 40), count: 6, every: 0.3), { _ in })
        case "blocks": return (BlocksProp(at: CGPoint(x: 400, y: 300)), { _ in })
        case "toyMouse": return (ToyMouseProp(in: r.insetBy(dx: 40, dy: 40), floor: 450), { _ in })
        case "matrix": return (MatrixRainProp(r.insetBy(dx: 40, dy: 80)), { _ in })
        case "toaster": return (ToasterProp(at: CGPoint(x: 400, y: 450)), { _ in })
        case "campfire": return (CampfireProp(at: CGPoint(x: 400, y: 450), size: 64), { _ in })
        case "balloon": return (BalloonProp(over: a, text: "It looks like you’re writing code. Would you like", popAt: 2.4), { _ in })
        case "paper":
            let p = PaperSheetProp(x: 400, floor: 500, size: 64)
            return (p, { if $0 == 80 { p.lift = 3 }; if $0 == 100 { p.leave() } })
        default: return nil
        }
    }

    /// The director wakes only the screens a prop's bounds reach: ink
    /// outside them would be cut off at a display's edge. Each prop is played
    /// through four seconds of its life and looked at as it goes.
    @Test(arguments: propNames)
    func aPropKeepsItsInkWithinItsBounds(_ name: String) throws {
        let st = IslandStage(box: Self.room, pointer: { .zero })
        let a = SceneActor(buddy: .luna, clock: SceneClock(), home: .zero)
        a.place(stage: st, at: CGPoint(x: 400, y: 350))
        a.size = 64
        let (p, poke) = try #require(staged(name, actor: a, stage: st))
        let looks: Set<Int> = [1, 4, 8, 13, 20, 24, 27, 45, 70, 95, 119]
        var inked = 0
        for step in 1...120 {
            poke(step)
            p.update(1.0 / 30)
            if p.dead { break }
            guard looks.contains(step) else { continue }
            let bounds = try #require(p.bounds, "\(name) says where it draws")
            #expect(bounds.width < Self.canvas.width && bounds.height < Self.canvas.height, "\(name) says more than everywhere")
            guard let ink = inkBox(try #require(image(Self.canvas) { p.draw($0) })) else { continue }
            inked += 1
            // A pixel is inked whole by an edge that only grazes it.
            #expect(bounds.insetBy(dx: -1, dy: -1).contains(ink), "\(name) at \(step)/30 s: ink \(ink) outside \(bounds)")
        }
        #expect(inked > 0, "\(name) was seen")
    }

    /// The buddy has no bounds of its own: the director counts three of its
    /// sizes around it as where it draws. What it holds stays inside,
    /// raised high as it is on the way over.
    @Test(arguments: heldKinds)
    func whatTheBuddyHoldsStaysWithinItsReach(_ kind: HeldProp.Kind) throws {
        let a = actor()
        a.place(stage: IslandStage(box: Self.room, pointer: { .zero }), at: CGPoint(x: 400, y: 350))
        a.size = 64
        let reach = SceneDirector.reach(of: a)
        for t: CGFloat in [0.1, 0.4, 0.9, 1.7] {
            var h = HeldProp(kind: kind, t: t)
            if kind == .placard { h.event = SceneEventKind.github.sample }
            let img = try #require(image(Self.canvas) { drawHeldProp($0, actor: a, h) })
            let ink = try #require(inkBox(img), "\(kind) at \(t)")
            #expect(reach.contains(ink), "\(kind) at \(t): ink \(ink) outside \(reach)")
        }
    }

    /// So do the buddy, its shadow on the floor far below, and everything
    /// it gives off: every kind of particle, and the words it says.
    @Test func theBuddyItsShadowAndItsParticlesStayWithinItsReach() throws {
        let st = IslandStage(box: Self.room, pointer: { .zero })
        let a = actor()
        a.place(stage: st, at: CGPoint(x: 400, y: 250))
        a.size = 64
        let reach = SceneDirector.reach(of: a)
        for type in Particle.ParticleType.allCases where type != .txt { a.engine.emit(type, count: 3) }
        a.engine.emitAt(.txt, count: 1, x: 0.6, y: -0.8, vx: 0.1, vy: -0.2, life: 1.4, spread: 0, text: "never mind")
        var inked = 0, lowest: CGFloat = 0
        for step in 1...60 {
            a.update(dt: 1.0 / 30)
            guard step.isMultiple(of: 6) else { continue }
            let img = try #require(image(Self.canvas) { ctx in
                drawContactShadow(ctx, actor: a, stage: st)
                // As the overlay draws it: the engine's canvas is the buddy's size over 0.6.
                let w = a.size / 0.6
                var c = ctx
                c.translateBy(x: a.x - w / 2, y: a.y - w / 2)
                a.engine.drawAll(context: c, size: CGSize(width: w, height: w), at: CACurrentMediaTime())
            })
            guard let ink = inkBox(img) else { continue }
            inked += 1
            lowest = max(lowest, ink.maxY)
            #expect(reach.contains(ink), "at \(step)/30 s: ink \(ink) outside \(reach)")
        }
        #expect(inked > 0)
        #expect(lowest >= Self.room.maxY, "the shadow on the floor was among it")
    }

    // MARK: What a prop's frame costs

    /// The largest difference between two pictures, in any channel of any pixel, of 255.
    private func difference(_ a: CGImage, _ b: CGImage) -> Int {
        let (x, _, _) = BuddyRendering.pixels(a), (y, _, _) = BuddyRendering.pixels(b)
        guard x.count == y.count else { return 255 }
        var worst = 0
        for i in x.indices { worst = max(worst, abs(Int(x[i]) - Int(y[i]))) }
        return worst
    }

    /// The rain keeps each glyph it has resolved. It looks as it did when a
    /// `Text` was built and resolved for every glyph of every frame — drawn
    /// here that old way, from the same columns at the same moment.
    @Test func theRainLooksAsItDidWithEveryGlyphResolvedEveryFrame() throws {
        let r = CGRect(x: 20, y: 30, width: 360, height: 140), size = CGSize(width: 400, height: 200)
        let m = MatrixRainProp(r)
        for frames in [3, 20, 45] {
            for _ in 0..<frames { m.update(1.0 / 30) }
            let kept = try #require(image(size) { m.draw($0) })
            let t = m.t, cols = m.cols
            let fresh = try #require(image(size) { ctx in
                for c in cols {
                    for j in 0..<5 {
                        let y = r.minY + (t * c.s * 80 + c.o * r.height + CGFloat(j) * 13).truncatingRemainder(dividingBy: r.height + 30) - 20
                        let code = 0x30A0 + (Int(c.x * 7) + j * 13 + Int(t * 6)) % 90
                        ctx.draw(Text(String(UnicodeScalar(code).map(Character.init) ?? "ア")).font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(Color(.sRGB, red: 124 / 255, green: 1, blue: 178 / 255, opacity: 0.12 + 0.12 * CGFloat(j))), at: CGPoint(x: c.x, y: y))
                    }
                }
            })
            #expect(BuddyRendering.coverage(fresh, alpha: 20) > 0.01, "the rain is there to compare")
            #expect(difference(kept, fresh) <= 2, "after \(frames) more frames: \(difference(kept, fresh))")
        }
    }

    /// The balloon's line is wrapped once and kept, where it was wrapped every frame.
    @Test func theBalloonBreaksItsLineWhereItDid() {
        #expect(BalloonProp.wrap("It looks like you’re writing code. Would you like", size: 64)
                == ["It looks like you’re", "writing code. Would you", "like"])
        #expect(BalloonProp.wrap("hoo", size: 64) == ["hoo"])
    }

    /// Where the lines break depends on the buddy's size: one kept for a
    /// buddy of 64 is not drawn for a buddy of 46.
    @Test func theBalloonWrapsAgainForABuddyOfAnotherSize() throws {
        let size = CGSize(width: 400, height: 300), text = "Would you like some help with that"
        #expect(BalloonProp.wrap(text, size: 64) == ["Would you like some help", "with that"])
        #expect(BalloonProp.wrap(text, size: 46) == ["Would you like some", "help with that"])
        func balloon(_ a: SceneActor) -> BalloonProp {
            let b = BalloonProp(over: a, text: text, popAt: 60)
            for _ in 0..<90 { b.update(1.0 / 30) }
            return b
        }
        let a = actor(), b = actor()
        a.place(stage: IslandStage(box: CGRect(x: 0, y: 0, width: 400, height: 300), pointer: { .zero }), at: CGPoint(x: 100, y: 220))
        b.place(stage: IslandStage(box: CGRect(x: 0, y: 0, width: 400, height: 300), pointer: { .zero }), at: CGPoint(x: 100, y: 220))
        let grown = balloon(a), small = balloon(b)
        a.size = 64
        _ = image(size) { grown.draw($0) }   // wrapped for 64
        a.size = 46; b.size = 46
        let again = try #require(image(size) { grown.draw($0) }), once = try #require(image(size) { small.draw($0) })
        #expect(BuddyRendering.coverage(once, alpha: 20) > 0.01)
        #expect(difference(again, once) == 0)
    }
}
