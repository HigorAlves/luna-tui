import SwiftUI
import LunaDesign

/// The state ring and the state pip — how a buddy shows a session's
/// state besides its face and motion. From `ringFill` and `statePip` in
/// docs/design/animations/buddies.js.
@MainActor
public enum StateCueRenderer: Sendable {

    /// How the ring moves for a state: its motion carries the state, so it reads
    /// without colour. An arc spins while working, two orbit while thinking, one
    /// sweeps while searching; the ring pulses when the user is needed, is dashed
    /// when paused, dim and breathing while asleep.
    public enum RingMotion: Equatable, Sendable { case spin, orbit, sweep, solid, pulse, dashed, dim, dashSpin }

    /// The symbol in the pip, so the state never rests on colour alone.
    public enum PipGlyph: Equatable, Sendable { case dots, search, check, cross, bang, question, pause, z, dizzy }

    public static func ring(for state: BotState) -> RingMotion? {
        switch state {
        case .idle: nil
        case .working: .spin
        case .thinking: .orbit
        case .searching: .sweep
        case .finished, .error: .solid
        case .approval, .question: .pulse
        case .ratelimit: .dashed
        case .sleeping: .dim
        case .dizzy: .dashSpin
        }
    }

    static func pip(for state: BotState) -> PipGlyph? {
        switch state {
        case .idle: nil
        case .working, .thinking: .dots
        case .searching: .search
        case .finished: .check
        case .error: .cross
        case .approval: .bang
        case .question: .question
        case .ratelimit: .pause
        case .sleeping: .z
        case .dizzy: .dizzy
        }
    }

    /// The pip's radius at rest, and the radius it needs to carry a symbol.
    static func pipRadius(R: CGFloat) -> CGFloat { max(3.4, R * 0.22) }
    static let pipSymbolRadius: CGFloat = 4.5

    /// Whether the ring or the pip moves with time alone for `state`, drawn
    /// at radius `R` — in which case the buddy needs every frame. A solid or
    /// dashed ring and a pip too small to show its dots hold still.
    /// A ring someone else turns (`RingLoop`) is not the canvas's to redraw.
    static func isAnimated(state: BotState, cue: StateCue, R: CGFloat, morph: CGFloat, ringLoopsOutside: Bool = false) -> Bool {
        let motion = ring(for: state)
        let turnedElsewhere = ringLoopsOutside && loop(for: state) != nil
        if cue.showsRing, let motion, motion != .solid, motion != .dashed, morph < 0.5, !turnedElsewhere { return true }
        guard cue.showsPip, let glyph = pip(for: state), morph < 0.5 else { return false }
        return motion == .pulse || (glyph == .dots && pipRadius(R: R) >= pipSymbolRadius)
    }

    // MARK: Ring

    /// The silhouette grown by `r`: itself, plus its outline stroked 2r wide with round joins.
    static func dilate(_ p: Path, _ r: CGFloat) -> Path {
        p.union(p.strokedPath(StrokeStyle(lineWidth: r * 2, lineCap: .round, lineJoin: .round)))
    }

    /// A band at a constant `gap` outside the silhouette, `width` wide. This
    /// is what the ring is; `fillBand` is how it is drawn.
    static func ringBand(_ silhouette: Path, gap: CGFloat, width: CGFloat) -> Path {
        dilate(silhouette, gap + width).subtracting(dilate(silhouette, gap))
    }

    /// Paints the band `ringBand` describes without building it: everything
    /// within `gap + width` of the outline, then the silhouette grown by the
    /// gap rubbed out of it. The two unions and the subtraction the path takes
    /// cost 1 to 4 ms, every frame the ring shows — which is for as long as a
    /// session works; three strokes into a layer cost next to nothing.
    static func fillBand(_ ctx: GraphicsContext, around silhouette: Path, gap: CGFloat, width: CGFloat,
                         with shading: GraphicsContext.Shading) {
        func round(_ reach: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: reach * 2, lineCap: .round, lineJoin: .round) }
        ctx.drawLayer { layer in
            layer.stroke(silhouette, with: shading, style: round(gap + width))
            layer.blendMode = .destinationOut
            layer.stroke(silhouette, with: .color(.black), style: round(gap))
            layer.fill(silhouette, with: .color(.black))
        }
    }

    private static func pulse(_ state: BotState, _ t: CGFloat) -> CGFloat {
        0.5 + 0.5 * sin(t * (state == .approval ? 5.5 : 3.2))
    }

    /// Draws the ring around `silhouette`, in the buddy's own coordinates.
    static func drawRing(_ ctx: GraphicsContext, silhouette: Path, f: BuddyFrame) {
        guard let motion = ring(for: f.state) else { return }
        let vis = BuddyKit.clamp(1 - f.morph * 2, 0, 1)
        guard vis > 0.01 else { return }
        let t = f.time, R = f.R, c = RGB(f.stateConfig.color)
        let p = motion == .pulse ? pulse(f.state, t) : 0
        let gap = max(1.6, R * 0.1), width = max(1.3, R * 0.055) * (1 + 0.4 * p)
        var ctx = ctx
        ctx.opacity *= vis

        /// A conic mask: `arcs` (start, length in turns) at full strength over a faint track.
        func arcs(_ list: [(CGFloat, CGFloat)], base: CGFloat, rotate: CGFloat = 0) -> GraphicsContext.Shading {
            var segs: [(CGFloat, CGFloat)] = []
            for (s0, len) in list {
                let st = (s0.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
                if st + len > 1 { segs.append((st, 1)); segs.append((0, st + len - 1)) } else { segs.append((st, st + len)) }
            }
            segs.sort { $0.0 < $1.0 }
            var stops: [Gradient.Stop] = []
            if segs.isEmpty { stops.append(.init(color: c.color(base), location: 0)) }
            for (a, b) in segs {
                stops += [.init(color: c.color(base), location: a), .init(color: c.color(1), location: a),
                          .init(color: c.color(1), location: b), .init(color: c.color(base), location: b)]
            }
            return .conicGradient(Gradient(stops: stops), center: .zero, angle: .radians(-.pi / 2 + rotate * .pi * 2))
        }
        func dashes(_ n: Int, _ on: CGFloat, rotate: CGFloat) -> GraphicsContext.Shading {
            arcs((0..<n).map { (CGFloat($0) / CGFloat(n), on / CGFloat(n)) }, base: 0, rotate: rotate)
        }

        let shading: GraphicsContext.Shading
        switch motion {
        case .spin:     shading = arcs([(t * 0.55, 0.28)], base: 0.22)
        case .orbit:    shading = arcs([(t * 0.16, 0.12), (t * 0.16 + 0.5, 0.12)], base: 0.22)
        case .sweep:    shading = arcs([((0.5 + 0.5 * sin(t * 2.2)) * 0.55, 0.2)], base: 0.22)
        case .pulse:    shading = .color(c.color(0.55 + 0.45 * p))
        case .dashed:   shading = dashes(16, 0.55, rotate: 0)
        case .dashSpin: shading = dashes(16, 0.5, rotate: t * 0.4)
        case .dim:      shading = .color(c.color(0.4 + 0.12 * sin(t * 1.2)))
        case .solid:    shading = .color(c.color())
        }
        fillBand(ctx, around: silhouette, gap: gap, width: width, with: shading)
    }

    // MARK: Pip

    /// The pip: a dot at the lower right in the state colour, with a symbol once
    /// it is big enough to carry one.
    static func drawPip(_ ctx: GraphicsContext, f: BuddyFrame) {
        guard let glyph = pip(for: f.state), f.morph < 0.5 else { return }
        let R = f.R, t = f.time
        let pop = f.memory.eased("pip.\(f.state.rawValue)", 1, rate: 0.25)
        let pulseK: CGFloat = ring(for: f.state) == .pulse ? 1 + 0.12 * sin(t * (f.state == .approval ? 5.5 : 3.2)) : 1
        let r = pipRadius(R: R) * pop * pulseK
        let c = RGB(f.stateConfig.color)
        let ink: Color = c.luminance > 0.55 ? Color(hex: "#0B0D12") : .white
        var p = ctx
        p.translateBy(x: f.rx * 0.72, y: f.ry * 0.68)
        p.fill(BuddyKit.circle(0, 0, r + max(1.2, r * 0.22)), with: .color(Color(hex: "#0B0D12")))
        p.fill(BuddyKit.circle(0, 0, r), with: .color(c.color()))
        guard r >= pipSymbolRadius else { return }
        let u = r * 0.5, lw = max(1, r * 0.2)
        let stroke = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        func line(_ pts: [CGPoint]) -> Path { var q = Path(); q.addLines(pts); return q }
        switch glyph {
        case .dots:
            for i in -1...1 {
                let b = max(0, sin(t * (f.state == .working ? 7 : 4) - CGFloat(i) * 0.9)) * u * 0.35
                p.fill(BuddyKit.circle(CGFloat(i) * u * 0.75, -b, max(0.7, r * 0.12)), with: .color(ink))
            }
        case .search:
            p.stroke(BuddyKit.circle(-u * 0.2, -u * 0.2, u * 0.55), with: .color(ink), style: stroke)
            p.stroke(line([CGPoint(x: u * 0.2, y: u * 0.2), CGPoint(x: u * 0.75, y: u * 0.75)]), with: .color(ink), style: stroke)
        case .check:
            p.stroke(line([CGPoint(x: -u * 0.75, y: 0), CGPoint(x: -u * 0.2, y: u * 0.55), CGPoint(x: u * 0.8, y: -u * 0.55)]), with: .color(ink), style: stroke)
        case .cross:
            p.stroke(line([CGPoint(x: -u * 0.6, y: -u * 0.6), CGPoint(x: u * 0.6, y: u * 0.6)]), with: .color(ink), style: stroke)
            p.stroke(line([CGPoint(x: u * 0.6, y: -u * 0.6), CGPoint(x: -u * 0.6, y: u * 0.6)]), with: .color(ink), style: stroke)
        case .pause:
            p.stroke(line([CGPoint(x: -u * 0.35, y: -u * 0.6), CGPoint(x: -u * 0.35, y: u * 0.6)]), with: .color(ink), style: stroke)
            p.stroke(line([CGPoint(x: u * 0.35, y: -u * 0.6), CGPoint(x: u * 0.35, y: u * 0.6)]), with: .color(ink), style: stroke)
        case .bang, .question, .z, .dizzy:
            let s = glyph == .bang ? "!" : glyph == .question ? "?" : glyph == .z ? "z" : "@"
            p.draw(Text(s).font(.system(size: r * 1.35, weight: .heavy)).foregroundColor(ink), at: CGPoint(x: 0, y: r * 0.06))
        }
    }
}
