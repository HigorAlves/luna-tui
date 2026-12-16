import SwiftUI
import BuddyEngine
import LunaDesign

/// One screen's share of a scene: the props, the buddy and what it
/// holds, its message card and its shoo button. Everything is placed in global
/// top-left points and drawn shifted by this screen's origin. The director
/// ticks the scene; this view only draws it.
struct SceneOverlayView: View {
    let director: SceneDirector
    /// Which of the director's screens this view covers.
    let screen: Int
    /// The global top-left point of the screen this view covers.
    let origin: CGPoint

    @State private var press: Press?

    private struct Press {
        enum Kind { case actor, shoo, none }
        let kind: Kind
        let start: CGPoint
        var dragging = false
        var last: Double
    }

    var body: some View {
        // A canvas the size of a display is redrawn whole each frame, with
        // or without a buddy on it: while the scene is on another screen
        // this one's timeline sleeps and its card is not built. The canvas
        // and its gesture stay, so a carry begun here goes on as the buddy
        // is taken across.
        let live = director.touched.contains(screen)
        ZStack(alignment: .topLeading) {
            TimelineView(.animation(paused: !live)) { _ in
                let frameTime = CACurrentMediaTime()
                Canvas { ctx, size in
                    var c = ctx
                    c.translateBy(x: -origin.x, y: -origin.y)
                    draw(c, at: frameTime)
                }
            }
            .contentShape(Rectangle())
            .gesture(touch)
            if live, let card = director.card {
                SceneCardView(card: card, director: director, origin: origin)
            }
        }
        .ignoresSafeArea()
    }

    // MARK: Drawing

    private func draw(_ ctx: GraphicsContext, at frameTime: Double) {
        guard let a = director.actor, a.out, let st = director.stage else { return }
        var c = ctx
        if let island = st as? IslandStage {
            let r = island.clip
            c.clip(to: Path(roundedRect: CGRect(x: r.minX, y: r.minY - 40, width: r.width, height: r.height + 40), cornerRadius: 32))
            if island.box.width > island.size * 3, !island.box.contains(director.pointer()) { drawFirefly(c, island.pointer()) }
        }
        for p in director.props where p.behind { p.draw(c) }
        if let w = a.behind {
            // Behind a window: the window's frame is cut out of the buddy.
            var b = c
            var outside = Path(CGRect(x: a.x - a.size * 2, y: a.y - a.size * 2, width: a.size * 4, height: a.size * 4))
            outside.addRect(w.frame)
            b.clip(to: outside, style: FillStyle(eoFill: true))
            drawActor(b, a, at: frameTime)
        } else {
            drawContactShadow(c, actor: a, stage: st)
            drawActor(c, a, at: frameTime)
        }
        for p in director.props where !p.behind { p.draw(c) }
        if let h = director.held { drawHeldProp(c, actor: a, h) }
        if let s = director.shooButton(pointer: director.pointer()) { drawShoo(c, s) }
    }

    /// The buddy from its own engine, placed, turned and faded.
    private func drawActor(_ ctx: GraphicsContext, _ a: SceneActor, at frameTime: Double) {
        let w = a.size / 0.6
        var c = ctx
        c.translateBy(x: a.x, y: a.y)
        c.rotate(by: .radians(a.rot))
        c.opacity *= a.alpha
        if a.thrust > 0.05 {   // a floater hovers on a small thruster
            let f = a.thrust * (1 + 0.2 * sin(CGFloat(frameTime) * 25))
            c.fill(BuddyKit.ellipse(0, a.size * 0.56 + a.size * 0.12 * f, a.size * 0.07, a.size * 0.14 * f), with: .color(Color(hex: "#FFB347")))
            c.fill(BuddyKit.ellipse(0, a.size * 0.54 + a.size * 0.08 * f, a.size * 0.035, a.size * 0.07 * f), with: .color(Color(hex: "#FFF3C4")))
        }
        c.translateBy(x: -w / 2, y: -w / 2)
        a.engine.drawAll(context: c, size: CGSize(width: w, height: w), at: frameTime)
    }

    private func drawShoo(_ ctx: GraphicsContext, _ p: CGPoint) {
        ctx.fill(BuddyKit.circle(p.x, p.y, 9), with: .color(Color(.sRGB, red: 20 / 255, green: 22 / 255, blue: 28 / 255, opacity: 0.92)))
        ctx.stroke(BuddyKit.circle(p.x, p.y, 9), with: .color(Color.white.opacity(0.25)), lineWidth: 1)
        var x = Path()
        x.move(to: CGPoint(x: p.x - 3.2, y: p.y - 3.2)); x.addLine(to: CGPoint(x: p.x + 3.2, y: p.y + 3.2))
        x.move(to: CGPoint(x: p.x + 3.2, y: p.y - 3.2)); x.addLine(to: CGPoint(x: p.x - 3.2, y: p.y + 3.2))
        ctx.stroke(x, with: .color(Color(hex: "#E8EAF0")), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
    }

    /// What an island buddy watches while the pointer is elsewhere.
    private func drawFirefly(_ ctx: GraphicsContext, _ p: CGPoint) {
        ctx.fill(BuddyKit.circle(p.x, p.y, 7), with: BuddyKit.radial([(0, Color(.sRGB, red: 1, green: 228 / 255, blue: 120 / 255, opacity: 0.35)),
                                                                              (1, Color(.sRGB, red: 1, green: 228 / 255, blue: 120 / 255, opacity: 0))], p, 0, 7))
        ctx.fill(BuddyKit.circle(p.x, p.y, 2.6), with: .color(Color(.sRGB, red: 1, green: 228 / 255, blue: 120 / 255, opacity: 0.95)))
    }

    // MARK: Touch

    /// Click it, carry and toss it, or shoo it — told apart by how far the press moves.
    private var touch: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                let p = CGPoint(x: v.location.x + origin.x, y: v.location.y + origin.y), now = CACurrentMediaTime()
                if press == nil {
                    let start = CGPoint(x: v.startLocation.x + origin.x, y: v.startLocation.y + origin.y)
                    let kind: Press.Kind
                    if let s = director.shooButton(pointer: start), hypot(start.x - s.x, start.y - s.y) <= 10 { kind = .shoo }
                    else if director.hitsBuddy(start) { kind = .actor }
                    else { kind = .none }
                    press = Press(kind: kind, start: start, last: now)
                }
                guard var pr = press, pr.kind == .actor else { return }
                if !pr.dragging && hypot(p.x - pr.start.x, p.y - pr.start.y) > 4 { pr.dragging = director.grab() }
                if pr.dragging { director.drag(to: p, dt: CGFloat(now - pr.last)) }
                pr.last = now
                press = pr
            }
            .onEnded { v in
                defer { press = nil }
                guard let pr = press else { return }
                let p = CGPoint(x: v.location.x + origin.x, y: v.location.y + origin.y)
                switch pr.kind {
                case .actor: if pr.dragging { director.release() } else { director.click() }
                case .shoo: if hypot(p.x - pr.start.x, p.y - pr.start.y) < 12 { director.shoo() }
                case .none: break
                }
            }
    }
}
