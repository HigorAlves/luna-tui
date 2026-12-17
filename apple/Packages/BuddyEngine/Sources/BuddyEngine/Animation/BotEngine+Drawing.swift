import SwiftUI
import LunaDesign

/// How a frame of the buddy is painted: the hands behind, the buddy — its
/// ring, its body by its design, the mailbox slot, its pip — then the badge
/// and the particles in front.
extension BotEngine {

    /// Everything one frame shows.
    public func drawAll(context: GraphicsContext, size: CGSize, at frameTime: Double) {
        drawHandsBehind(context: context, size: size, at: frameTime)
        draw(context: context, size: size, at: frameTime)
        drawBadgeAndParticles(context: context, size: size, at: frameTime)
    }

    public func draw(context: GraphicsContext, size: CGSize, at frameTime: Double) {
        let (frame, center) = buddyFrame(size: size, at: frameTime)
        drawnR = frame.R
        var ctx = context
        ctx.translateBy(x: center.x, y: center.y)
        if tilt != 0 { ctx.rotate(by: .radians(tilt)) }
        ctx.scaleBy(x: sx, y: sy)

        // The ring goes round everything the buddy is — body and parts —
        // behind it; the pip sits on top. A ring the host turns is the host's
        // to draw (`ringLoop`).
        let design = drawn
        let turnedElsewhere = ringLoopsOutside && StateCueRenderer.loop(for: state) != nil
        if cue.showsRing, !turnedElsewhere { StateCueRenderer.drawRing(ctx, silhouette: design.silhouette(frame), f: frame) }
        design.paint(ctx, frame)
        drawMailboxSlot(ctx, path: frame.geometry.path, R: frame.R)
        if cue.showsPip { StateCueRenderer.drawPip(ctx, f: frame) }
    }

    // MARK: - The buddy

    /// The wave in progress, as buddies read it: seconds in, and a strength
    /// that eases in over 180 ms and out over the last 200 ms.
    func currentWave(at now: Double) -> Wave? {
        guard waveStart > 0, now >= waveStart, now < waveUntil else { return nil }
        let w = CGFloat(now - waveStart)
        return Wave(w: w, k: min(1, w / 0.18) * min(1, CGFloat(waveUntil - now) / 0.2))
    }

    /// What the buddy is given to paint itself this frame, and where its centre is.
    func buddyFrame(size: CGSize, at frameTime: Double) -> (frame: BuddyFrame, center: CGPoint) {
        let design = drawn
        // The body's radius is three tenths of the canvas's width.
        let R = 0.3 * size.width
        memory.beginDraw(at: frameTime)
        let t = CGFloat(frameTime - t0)
        let wave = currentWave(at: frameTime), emote = emoteProgress(at: frameTime)
        let geometry = design.shape(R: R, morph: morph, time: t, yaw: yaw, wave: wave, emote: emote, memory: memory)
        // Its bob and its own offset fade as it becomes a mailbox.
        let lift = R * (design.centerOffsetY + design.bob(time: t)) * (1 - morph)
        let center = CGPoint(x: size.width / 2 + ox * R, y: size.height / 2 + particleOverhang / 2 + oy * R + lift)
        let frame = BuddyFrame(
            R: R, morph: morph, time: t, geometry: geometry, pose: pose, state: state, stateConfig: cfg,
            stateColor: RGB(col.0, col.1, col.2), taskColor: bodyColor.map(RGB.init), wave: wave, emote: emote,
            cue: cue, tintBody: tintBody,
            palette: Palette(defaults: design.defaultPalette, overrides: paletteOverrides), memory: memory,
            drawEyes: { [unowned self] c, face in self.drawEyes(design, c, face, R: R, at: frameTime) })
        return (frame, center)
    }

    /// The ring for a host that turns it, as this frame draws the buddy: nil
    /// when there is no ring, or its motion is not a rotation, or nobody
    /// outside is turning it.
    public func ringLoop(size: CGSize, at frameTime: Double) -> RingLoop? {
        guard ringLoopsOutside, cue.showsRing, let kind = StateCueRenderer.loop(for: state) else { return nil }
        // It fades out as the buddy becomes a mailbox, gone halfway.
        let opacity = BuddyKit.clamp(1 - 2 * morph, 0, 1)
        guard opacity > 0.01 else { return nil }
        let (frame, center) = buddyFrame(size: size, at: frameTime)
        return RingLoop(kind: kind, color: RGB(cfg.color), silhouette: drawn.silhouette(frame), center: center,
                        tilt: tilt, scale: CGSize(width: sx, height: sy),
                        gap: max(1.6, 0.1 * frame.R), width: max(1.3, 0.055 * frame.R), opacity: opacity)
    }

    /// The eyes, on the face the design gives, as if on a sphere: they slide
    /// with the yaw, squeeze towards the edge, and go out of sight round the
    /// back. A mailbox has a chewing face, or wide eyes over a file.
    private func drawEyes(_ design: any BuddyDesign, _ ctx: GraphicsContext, _ face: Face, R: CGFloat, at frameTime: Double) {
        var shape = eyeOverride ?? cfg.eye
        if morph > 0.5 {
            if isChewing { shape = .happy } else if slotHTarget > 0.05 || slotH > 0.10 { shape = .cup }
        }
        let eyes = design.eyes
        for side in [-1.0, 1.0] as [CGFloat] {
            let across = side * eyes.spacing + yaw
            // The pitch wrapped into −π…π, so a roll brings the eyes back round.
            let up = Self.wrapped(eyes.pitch + pitch + roll)
            let depth = cos(across) * cos(up)
            guard depth > 0.04 else { continue }
            // Seen edge-on they narrow; a mailbox's face is flat, so less so.
            let squeeze = CGSize(width: Ease.lerp(max(0.18, cos(across)), 1, 0.7 * morph),
                                 height: Ease.lerp(max(0.18, cos(up)), 1, 0.7 * morph))
            var eye = ctx
            eye.translateBy(x: sin(across) * cos(up) * face.tx, y: face.cy - sin(up) * face.ty)
            eye.scaleBy(x: squeeze.width, y: squeeze.height)
            let w = R * eyes.width * es, h = R * eyes.height * es
            if let led = face.led { BuddyKit.ledGlow(eye, w: w, h: h, led: led, alpha: face.glow) }
            BuddyKit.eye(eye, shape, w: w, h: h, open: open, sd: side, ink: face.ink, time: CGFloat(frameTime), square: face.square)
        }
    }

    /// An angle brought into −π…π.
    private static func wrapped(_ angle: CGFloat) -> CGFloat {
        let turn = 2 * CGFloat.pi
        return ((angle + .pi).truncatingRemainder(dividingBy: turn) + turn).truncatingRemainder(dividingBy: turn) - .pi
    }

    /// The mailbox's slot, clipped inside the body: a light rim along the
    /// top, and an opening that a spring widens with a lit lower lip.
    private func drawMailboxSlot(_ ctx: GraphicsContext, path: Path, R: CGFloat) {
        guard morph > 0.05 else { return }
        let width = 1.80 * R * morph, height = slotH * R * morph
        let top = -R * (0.88 + 0.06 * morph), slotTop = top + 0.08 * R * morph
        let line = { (from: CGPoint, to: CGPoint) in Path { $0.move(to: from); $0.addLine(to: to) } }
        var box = ctx
        box.clip(to: path)
        box.stroke(line(CGPoint(x: -0.90 * R * morph, y: top + 1), CGPoint(x: 0.90 * R * morph, y: top + 1)),
                   with: .color(.white.opacity(0.55 * Double(morph))), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        guard height > 0.8 else { return }
        let slot = CGRect(x: -width / 2, y: slotTop, width: width, height: height)
        let corner = min(width / 2, height / 2)
        box.fill(Path(roundedRect: slot, cornerRadius: corner),
                 with: .linearGradient(Gradient(colors: [Color(red: 0.027, green: 0.031, blue: 0.039),
                                                         Color(red: 0.063, green: 0.075, blue: 0.102)]),
                                       startPoint: CGPoint(x: 0, y: slot.minY), endPoint: CGPoint(x: 0, y: slot.maxY)))
        if height > 4 {
            box.stroke(line(CGPoint(x: slot.minX + corner, y: slot.maxY - 0.5), CGPoint(x: slot.maxX - corner, y: slot.maxY - 0.5)),
                       with: .color(.white.opacity(0.28 * Double(morph))), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        }
    }

    // MARK: - Hands

    /// The two little hands peeking from behind the body's lower sides, for
    /// the designs that have them. In a wave the right one rises to eye height
    /// and wags while the left sways.
    func drawHandsBehind(context: GraphicsContext, size: CGSize, at frameTime: Double) {
        let R = 0.3 * size.width
        // Not at the closed island's size, where they would be a smudge.
        guard hands > 0.01, drawn.drawsHands, R > 14 else { return }
        // The original body's proportions, which the hands were placed by.
        let rx = 1.14 * R, ry = 0.88 * R
        let center = CGPoint(x: size.width / 2 + ox * R, y: size.height / 2 + particleOverhang / 2 + oy * R + 0.06 * R)
        let half = CGSize(width: 0.30 * ry * hands, height: 0.26 * ry * hands)
        let body = CGSize(width: rx * sx, height: ry * sy), tall = 2 * ry
        let waving = waveStart > 0 && frameTime >= waveStart && frameTime < waveUntil
        let w = CGFloat(frameTime - waveStart)
        let rest = { (side: CGFloat) in CGPoint(x: side * 1.08 * body.width, y: 0.70 * body.height) }

        for side in [-1.0, 1.0] as [CGFloat] {
            var at = rest(side), turn: CGFloat = 0
            if waving && side > 0 {
                let rise = Ease.out(min(1, w / 0.18))
                let up = CGPoint(x: 1.10 * body.width + 0.06 * tall * cos(13 * w),
                                 y: -0.15 * body.height - 0.14 * tall * sin(13 * w))
                at = CGPoint(x: Ease.lerp(at.x, up.x, rise), y: Ease.lerp(at.y, up.y, rise))
                turn = (-0.5 + 0.35 * sin(13 * w)) * rise
            } else if waving {
                at.y += 0.04 * tall * sin(6 * w)
            }
            // Turned with the body's lean.
            var hand = context
            hand.translateBy(x: center.x + cos(tilt) * at.x - sin(tilt) * at.y, y: center.y + sin(tilt) * at.x + cos(tilt) * at.y)
            if turn != 0 { hand.rotate(by: .radians(turn)) }
            let shape = Path(ellipseIn: CGRect(x: -half.width, y: -half.height, width: 2 * half.width, height: 2 * half.height))
            hand.fill(shape, with: .linearGradient(Gradient(colors: handColors),
                                                   startPoint: CGPoint(x: 0.7 * half.width, y: -0.85 * half.height),
                                                   endPoint: CGPoint(x: -0.8 * half.width, y: 0.9 * half.height)))
            hand.stroke(shape, with: .color(.black.opacity(0.08)), lineWidth: 1)
        }
    }

    /// Lit top to shaded bottom: a session's colour paled at the top, or a soft grey.
    private var handColors: [Color] {
        guard let bodyColor else {
            return [Color(red: 0.929, green: 0.929, blue: 0.937), Color(red: 0.769, green: 0.773, blue: 0.792)]
        }
        let (r, g, b) = Self.components(bodyColor)
        let pale = { (c: CGFloat) in Double(c + (1 - c) * 0.35) }
        return [Color(red: pale(r), green: pale(g), blue: pale(b)), Color(red: Double(r), green: Double(g), blue: Double(b))]
    }

    // MARK: - Badge and particles

    func drawBadgeAndParticles(context: GraphicsContext, size: CGSize, at frameTime: Double) {
        let R = 0.3 * size.width
        let center = CGPoint(x: size.width / 2 + ox * R, y: size.height / 2 + particleOverhang / 2 + oy * R + 0.06 * R)
        // The badge belongs to the Glow cue (the ring and the pip replace it
        // otherwise), and leaves a buddy turning into a mailbox.
        if let badge, badgeS > 0.01, morph < 0.25, design == nil || cue == .glow {
            drawBadge(badge, in: context, R: R, at: CGPoint(x: center.x - 0.72 * R * sx, y: center.y - 0.72 * R * sy), time: frameTime)
        }
        drawParticles(in: context, R: R, center: center)
    }

    /// Up and to the left of the body: three dots bobbing in a pill while at
    /// work, a "!" or "?" in a disc while waiting, a dot otherwise.
    private func drawBadge(_ badge: BadgeType, in context: GraphicsContext, R: CGFloat, at spot: CGPoint, time: Double) {
        var ctx = context
        ctx.translateBy(x: spot.x, y: spot.y)
        ctx.scaleBy(x: badgeS, y: badgeS)
        let disc = { (radius: CGFloat) in Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)) }
        let color = Color(cgColor: badge.color)
        switch badge {
        case .dots:
            let pill = CGSize(width: 0.72 * R, height: 0.36 * R)
            ctx.fill(Path(roundedRect: CGRect(x: -pill.width / 2, y: -pill.height / 2, width: pill.width, height: pill.height),
                          cornerRadius: pill.height / 2), with: .color(color))
            for i in 0..<3 {
                // Each a fifth of a beat behind the one before.
                let beat = ((CGFloat(time) * 2.4 - 0.22 * CGFloat(i)).truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
                let r = 0.055 * R * (1 + 0.4 * max(0, sin(2 * .pi * beat)))
                var dot = ctx
                dot.translateBy(x: 0.18 * R * CGFloat(i - 1), y: 0)
                dot.fill(disc(r), with: .color(.white))
            }
        case .bang, .question:
            ctx.fill(disc(0.3 * R), with: .color(.black))
            ctx.fill(disc(0.23 * R), with: .color(color))
            let mark: String = if case .bang = badge { "!" } else { "?" }
            ctx.draw(Text(mark).font(.system(size: 0.32 * R, weight: .black)).foregroundStyle(.white), at: CGPoint(x: 0, y: 0.02 * R))
        case .dot:
            ctx.fill(disc(0.2 * R), with: .color(.black))
            ctx.fill(disc(0.135 * R), with: .color(color))
        }
    }

    /// Each particle where its flight has taken it, fading in over its first
    /// fifth and out over the rest, growing a little as it goes.
    private func drawParticles(in context: GraphicsContext, R: CGFloat, center: CGPoint) {
        let unit = 1.3 * R
        for p in particles where p.age > 0 {
            let age = CGFloat(p.age), k = CGFloat(p.age / p.life)
            var ctx = context
            ctx.translateBy(x: center.x + (p.x + p.vx * age) * unit,
                            y: center.y + (p.y + p.vy * age + 0.5 * p.grav * age * age) * unit)
            ctx.opacity = Double(min(max(k < 0.2 ? k / 0.2 : 1 - (k - 0.2) / 0.8, 0), 1))
            drawParticle(p, in: ctx, size: R * p.size * (1 + 0.4 * k), age: age, k: k)
        }
    }

    private func drawParticle(_ p: Particle, in context: GraphicsContext, size s: CGFloat, age: CGFloat, k: CGFloat) {
        var ctx = context
        let hex = { (code: String) in Color(hex: code) }
        let oval = { (w: CGFloat, h: CGFloat) in Path(ellipseIn: CGRect(x: -w / 2, y: -h / 2, width: w, height: h)) }
        // A tag pops in over the first eighth of its life.
        let pop = k < 0.12 ? Ease.back(k / 0.12) : 1
        switch p.type {
        case .heart:
            ctx.rotate(by: .radians(0.3 * sin(6 * age)))
            ctx.fill(Self.heart(s), with: .color(hex("#FF4D6D")))
        case .star:
            ctx.rotate(by: .radians(p.rot + 2 * age))
            ctx.fill(Self.star(outer: s, inner: 0.45 * s), with: .color(hex("#F7B32B")))
        case .spark:
            ctx.rotate(by: .radians(p.rot))
            ctx.fill(Self.star(outer: 0.8 * s, inner: 0.18 * s), with: .color(.white))
        case .sweat, .tear:
            ctx.fill(Self.drop(s), with: .color(hex("#7CC7FF")))
        case .z:
            ctx.draw(Text("z").font(.system(size: 1.9 * s, weight: .bold)).foregroundStyle(Color(red: 0.82, green: 0.86, blue: 0.92)), at: .zero)
        case .bang, .q:
            // A round badge, ringed in the island's black.
            let r = 1.05 * s * pop, ring = max(1, 0.18 * s)
            let base = RGB(hex: p.type == .bang ? "#FFC83D" : "#9DB2FF")
            ctx.rotate(by: .radians(0.12 * sin(3 * age)))
            ctx.fill(oval(2 * (r + ring), 2 * (r + ring)), with: .color(hex("#0B0D12")))
            ctx.fill(oval(2 * r, 2 * r), with: .linearGradient(Gradient(colors: [base.mix(.white, 0.35).color(), base.color()]),
                                                               startPoint: CGPoint(x: 0, y: -r), endPoint: CGPoint(x: 0, y: r)))
            ctx.draw(Text(p.type == .bang ? "!" : "?").font(.system(size: max(1, 1.35 * r), weight: .black)).foregroundStyle(hex("#14100A")),
                     at: CGPoint(x: 0, y: 0.04 * r))
        case .txt:
            // A little speech tag: a white pill, dark words, a tail towards the buddy.
            let font = max(1, 1.05 * s)
            ctx.scaleBy(x: pop, y: pop)
            let words = ctx.resolve(Text(p.text ?? "").font(.system(size: font, weight: .bold)).foregroundStyle(hex("#16181E")))
            let w = words.measure(in: CGSize(width: 1000, height: 1000)).width + 1.1 * font, h = 1.55 * font
            ctx.fill(Path(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerRadius: h / 2), with: .color(.white))
            ctx.fill(Path { $0.addLines([CGPoint(x: -0.22 * w, y: h / 2 - 1), CGPoint(x: -0.32 * w, y: h / 2 + 0.5 * font),
                                         CGPoint(x: -0.05 * w, y: h / 2 - 1)]) }, with: .color(.white))
            ctx.draw(words, at: CGPoint(x: 0, y: 0.04 * font))
        case .note:
            // A note outlined in black, drawn four times a little off-centre and once on top.
            ctx.rotate(by: .radians(0.25 * sin(5 * age)))
            let font = Font.system(size: max(1, 2.2 * s), weight: .heavy), nudge = max(1, 0.12 * s)
            for (dx, dy) in [(-1.0, 0.0), (1, 0), (0, -1), (0, 1)] as [(CGFloat, CGFloat)] {
                ctx.draw(Text("♪").font(font).foregroundStyle(hex("#0B0D12")), at: CGPoint(x: dx * nudge, y: dy * nudge))
            }
            ctx.draw(Text("♪").font(font).foregroundStyle(hex("#C4B5FD")), at: .zero)
        case .vein:
            // Four throbbing arcs: the cross-popping vein of a cartoon temper.
            let throb = s * (1 + 0.15 * sin(14 * age))
            for i in 0..<4 {
                var arc = ctx
                arc.rotate(by: .radians(CGFloat(i) * .pi / 2 + .pi / 4))
                arc.stroke(Path { $0.addArc(center: CGPoint(x: 0.95 * throb, y: 0.95 * throb), radius: 0.6 * throb,
                                            startAngle: .radians(1.05 * .pi), endAngle: .radians(1.45 * .pi), clockwise: false) },
                           with: .color(hex("#FF4D5E")), style: StrokeStyle(lineWidth: max(1, 0.32 * s), lineCap: .round))
            }
        case .smoke:
            let puff = 2 * s * (1 + 1.5 * k)
            ctx.fill(oval(puff, puff), with: .color(Color(.sRGB, red: 205 / 255, green: 210 / 255, blue: 220 / 255, opacity: 0.5 * (1 - k))))
        case .petal:
            ctx.rotate(by: .radians(p.rot + 3 * age))
            ctx.fill(oval(1.4 * s, 0.7 * s), with: .color(hex("#FF8FB1")))
        case .ember:
            let r = 0.35 * s * (1 - 0.6 * k)
            ctx.fill(oval(2 * r, 2 * r), with: .color(hex("#FFB347")))
        case .feather:
            ctx.rotate(by: .radians(0.8 * sin(4 * age) + p.rot))
            ctx.fill(oval(1.6 * s, 0.56 * s), with: .color(hex("#A47A52")))
        case .zap:
            ctx.rotate(by: .radians(0.3 * p.rot))
            ctx.stroke(Path { $0.addLines([CGPoint(x: -0.2 * s, y: -s), CGPoint(x: 0.25 * s, y: -0.1 * s),
                                           CGPoint(x: -0.25 * s, y: 0.1 * s), CGPoint(x: 0.2 * s, y: s)]) },
                       with: .color(hex("#FFE45E")), style: StrokeStyle(lineWidth: max(1, 0.25 * s), lineJoin: .round))
        }
    }

    // MARK: - Shapes

    /// A heart `s` tall-ish, its point at the bottom.
    private static func heart(_ s: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 0.38 * s))
            path.addCurve(to: CGPoint(x: 0, y: -0.38 * s), control1: CGPoint(x: -1.05 * s, y: -0.15 * s),
                          control2: CGPoint(x: -0.5 * s, y: -0.95 * s))
            path.addCurve(to: CGPoint(x: 0, y: 0.38 * s), control1: CGPoint(x: 0.5 * s, y: -0.95 * s),
                          control2: CGPoint(x: 1.05 * s, y: -0.15 * s))
            path.closeSubpath()
        }
    }

    /// A five-pointed star, one point up.
    private static func star(outer: CGFloat, inner: CGFloat) -> Path {
        Path { path in
            path.addLines((0..<10).map { i in
                let radius = i.isMultiple(of: 2) ? outer : inner, angle = -.pi / 2 + CGFloat(i) * .pi / 5
                return CGPoint(x: radius * cos(angle), y: radius * sin(angle))
            })
            path.closeSubpath()
        }
    }

    /// A drop of water, round at the bottom.
    private static func drop(_ s: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: -s))
            path.addQuadCurve(to: CGPoint(x: 0, y: 0.6 * s), control: CGPoint(x: 0.8 * s, y: 0.2 * s))
            path.addQuadCurve(to: CGPoint(x: 0, y: -s), control: CGPoint(x: -0.8 * s, y: 0.2 * s))
        }
    }
}
